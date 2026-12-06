package mail

import (
	"bufio"
	"context"
	"net"
	"net/mail"
	"strings"
	"testing"
)

// fakeSMTP accepts one message without TLS or auth (like a local Mailpit) and returns the DATA it received.
func fakeSMTP(t *testing.T) (addr string, got chan string) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	got = make(chan string, 1)
	go func() {
		defer ln.Close()
		c, err := ln.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		r := bufio.NewReader(c)
		w := func(s string) { c.Write([]byte(s + "\r\n")) } //nolint:errcheck
		w("220 fake ESMTP")
		var data strings.Builder
		inData := false
		for {
			line, err := r.ReadString('\n')
			if err != nil {
				return
			}
			if inData {
				if line == ".\r\n" {
					inData = false
					w("250 queued")
					got <- data.String()
					continue
				}
				data.WriteString(line)
				continue
			}
			switch cmd := strings.ToUpper(strings.Fields(line + " x")[0]); cmd {
			case "EHLO", "HELO":
				w("250-fake")
				w("250 8BITMIME")
			case "MAIL", "RCPT", "RSET", "NOOP":
				w("250 ok")
			case "DATA":
				inData = true
				w("354 go ahead")
			case "QUIT":
				w("221 bye")
				return
			default:
				w("502 no")
			}
		}
	}()
	return ln.Addr().String(), got
}

func TestSMTPSendsToLocalServer(t *testing.T) {
	addr, got := fakeSMTP(t)
	host, port, _ := net.SplitHostPort(addr)
	s := SMTP{Host: host, Port: port, From: "2Tell Dev <no-reply@example.test>", TLSMode: "none"}
	_, text, html, err := Render("verify", Data{AppName: "2Tell", Domain: "panel.example.test",
		Link: "https://panel.example.test/my/verify#t=abcdefghijklmnopqrstuvwxyz", Locale: "fa"})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Send(context.Background(), Message{To: "customer@example.test", Subject: "تأیید ایمیل", Text: text, HTML: html}); err != nil {
		t.Fatal(err)
	}
	raw := <-got
	m, err := mail.ReadMessage(strings.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	if m.Header.Get("To") != "<customer@example.test>" || !strings.Contains(m.Header.Get("From"), "no-reply@example.test") {
		t.Fatalf("headers %v", m.Header)
	}
}

func TestSMTPRefusesWithoutSTARTTLS(t *testing.T) {
	addr, _ := fakeSMTP(t)
	host, port, _ := net.SplitHostPort(addr)
	s := SMTP{Host: host, Port: port, From: "x <no-reply@example.test>"} // default: STARTTLS required
	if err := s.Send(context.Background(), Message{To: "a@example.test", Subject: "s", Text: "t", HTML: "h"}); err == nil ||
		!strings.Contains(err.Error(), "STARTTLS") {
		t.Fatalf("sent without TLS: %v", err)
	}
}
