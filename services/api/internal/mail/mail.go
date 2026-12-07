// Package mail sends transactional email through a pluggable Sender (SMTP, Resend's HTTPS API, or hold). Messages are
// first written to the mail_outbox table in the same transaction as the change that causes them, and a worker sends
// them, so a crash never loses or duplicates a send silently. No provider credential is in this repository: the owner
// enters them in the super admin's Email settings (stored sealed) or in the server's environment (D31).
package mail

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"mime"
	"net"
	"net/mail"
	"net/smtp"
	"net/textproto"
	"strings"
	"sync"
	"time"
)

type Message struct {
	ID      string // stable per outbox row; providers that support it use it to drop duplicate sends
	To      string
	Subject string
	Text    string
	HTML    string
}

type Sender interface {
	Send(ctx context.Context, m Message) error
	Name() string
}

// ---- SMTP ----

type SMTP struct {
	Host     string
	Port     string
	User     string
	Password string
	From     string // "2Tell <no-reply@example.com>"
	TLSMode  string // "starttls" (default), "tls" (implicit, port 465) or "none" (local test servers only)
}

func (s SMTP) Name() string { return "smtp" }

func (s SMTP) Send(ctx context.Context, m Message) error { return classifySMTP(s.send(ctx, m)) }

// classifySMTP: 535/530 → auth_failed; other 5xx → invalid_request (permanent); 4xx, network → retry later.
func classifySMTP(err error) error {
	if err == nil {
		return nil
	}
	var me *Error
	if errors.As(err, &me) {
		return err
	}
	var te *textproto.Error
	if errors.As(err, &te) {
		d := fmt.Sprintf("SMTP %d", te.Code)
		switch {
		case te.Code == 535 || te.Code == 530 || te.Code == 534:
			return &Error{Class: ClassAuthFailed, Detail: d}
		case te.Code >= 500:
			return &Error{Class: ClassInvalidRequest, Detail: d}
		default:
			return &Error{Class: ClassUnavailable, Retryable: true, Detail: d}
		}
	}
	if strings.Contains(err.Error(), "STARTTLS") || strings.Contains(err.Error(), "MAIL_FROM") || strings.Contains(err.Error(), "recipient") {
		return &Error{Class: ClassInvalidRequest, Detail: "configuration: " + err.Error()}
	}
	return &Error{Class: ClassUnavailable, Retryable: true, Detail: "connection failed"}
}

func (s SMTP) send(ctx context.Context, m Message) error {
	from, err := mail.ParseAddress(s.From)
	if err != nil {
		return fmt.Errorf("MAIL_FROM: %w", err)
	}
	to, err := mail.ParseAddress(m.To)
	if err != nil {
		return fmt.Errorf("recipient: %w", err)
	}
	raw, err := Build(from, to, m)
	if err != nil {
		return err
	}
	addr := net.JoinHostPort(s.Host, s.Port)
	d := net.Dialer{Timeout: 15 * time.Second}
	var conn net.Conn
	if s.TLSMode == "tls" {
		conn, err = tls.DialWithDialer(&d, "tcp", addr, &tls.Config{ServerName: s.Host, MinVersion: tls.VersionTLS12})
	} else {
		conn, err = d.DialContext(ctx, "tcp", addr)
	}
	if err != nil {
		return err
	}
	defer conn.Close()
	if dl, ok := ctx.Deadline(); ok {
		conn.SetDeadline(dl) //nolint:errcheck
	} else {
		conn.SetDeadline(time.Now().Add(60 * time.Second)) //nolint:errcheck
	}
	c, err := smtp.NewClient(conn, s.Host)
	if err != nil {
		return err
	}
	defer c.Close()
	if s.TLSMode == "" || s.TLSMode == "starttls" {
		if ok, _ := c.Extension("STARTTLS"); !ok {
			return errors.New("the SMTP server does not offer STARTTLS")
		}
		if err := c.StartTLS(&tls.Config{ServerName: s.Host, MinVersion: tls.VersionTLS12}); err != nil {
			return err
		}
	}
	if s.User != "" {
		if err := c.Auth(smtp.PlainAuth("", s.User, s.Password, s.Host)); err != nil {
			return err
		}
	}
	if err := c.Mail(from.Address); err != nil {
		return err
	}
	if err := c.Rcpt(to.Address); err != nil {
		return err
	}
	w, err := c.Data()
	if err != nil {
		return err
	}
	if _, err := w.Write(raw); err != nil {
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	return c.Quit()
}

// Build renders a multipart/alternative UTF-8 message (text first, HTML second), bodies in base64.
func Build(from, to *mail.Address, m Message) ([]byte, error) {
	if strings.ContainsAny(m.Subject, "\r\n") {
		return nil, errors.New("subject contains a line break")
	}
	var b bytes.Buffer
	bnd := randomHex(12)
	idDomain := "localhost"
	if at := strings.LastIndex(from.Address, "@"); at >= 0 {
		idDomain = from.Address[at+1:]
	}
	hdr := func(k, v string) { fmt.Fprintf(&b, "%s: %s\r\n", k, v) }
	hdr("From", from.String())
	hdr("To", to.String())
	hdr("Subject", mime.BEncoding.Encode("utf-8", m.Subject))
	hdr("Date", time.Now().UTC().Format(time.RFC1123Z))
	hdr("Message-ID", "<"+randomHex(16)+"@"+idDomain+">")
	hdr("MIME-Version", "1.0")
	hdr("Auto-Submitted", "auto-generated")
	hdr("Content-Type", `multipart/alternative; boundary="`+bnd+`"`)
	b.WriteString("\r\n")
	part := func(ct, body string) {
		fmt.Fprintf(&b, "--%s\r\nContent-Type: %s; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n", bnd, ct)
		enc := base64.StdEncoding.EncodeToString([]byte(body))
		for len(enc) > 76 {
			b.WriteString(enc[:76] + "\r\n")
			enc = enc[76:]
		}
		b.WriteString(enc + "\r\n")
	}
	part("text/plain", m.Text)
	part("text/html", m.HTML)
	fmt.Fprintf(&b, "--%s--\r\n", bnd)
	return b.Bytes(), nil
}

func randomHex(n int) string {
	x := make([]byte, n)
	rand.Read(x) //nolint:errcheck
	return hex.EncodeToString(x)
}

// ---- development and tests ----

// Log prints messages to the log, links included. Development only (refused in production by the config).
type Log struct{ L *slog.Logger }

func (Log) Name() string { return "log" }
func (l Log) Send(_ context.Context, m Message) error {
	l.L.Info("mail (development log sender)", "to", m.To, "subject", m.Subject, "text", m.Text)
	return nil
}

// Hold keeps messages queued (production default until the owner configures a provider, and the owner's pause).
type Hold struct{}

func (Hold) Name() string { return "hold" }
func (Hold) Send(context.Context, Message) error {
	return &Error{Class: ClassHeld, Retryable: true, Detail: "mail is on hold (MAIL_MODE=hold or provider hold)"}
}

// Memory records messages, for tests.
type Memory struct {
	mu   sync.Mutex
	Msgs []Message
}

func (*Memory) Name() string { return "memory" }
func (m *Memory) Send(_ context.Context, msg Message) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.Msgs = append(m.Msgs, msg)
	return nil
}

func (m *Memory) Last(to string) (Message, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for i := len(m.Msgs) - 1; i >= 0; i-- {
		if strings.EqualFold(m.Msgs[i].To, to) {
			return m.Msgs[i], true
		}
	}
	return Message{}, false
}

func (m *Memory) Count(to string) int {
	m.mu.Lock()
	defer m.mu.Unlock()
	n := 0
	for _, x := range m.Msgs {
		if strings.EqualFold(x.To, to) {
			n++
		}
	}
	return n
}
