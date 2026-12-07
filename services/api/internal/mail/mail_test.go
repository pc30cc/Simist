package mail

import (
	"net/mail"
	"strings"
	"testing"
)

func TestRenderAllTemplatesBothLanguages(t *testing.T) {
	for _, name := range Templates() {
		for _, loc := range []string{"fa", "en"} {
			s, text, html, err := Render(name, Data{AppName: "تل‌دو", Domain: "panel.example.test",
				Link: "https://panel.example.test/my/verify#t=abc", Days: 14, Locale: loc})
			if err != nil {
				t.Fatalf("%s/%s: %v", name, loc, err)
			}
			if s == "" || !strings.Contains(s, "تل‌دو") {
				t.Fatalf("%s/%s subject %q", name, loc, s)
			}
			if !strings.Contains(text, "https://panel.example.test/my/verify#t=abc") || !strings.Contains(html, "https://panel.example.test/my/verify#t=abc") {
				t.Fatalf("%s/%s: link missing", name, loc)
			}
			wantDir := `dir="rtl"`
			if loc == "en" {
				wantDir = `dir="ltr"`
			}
			if !strings.Contains(html, wantDir) {
				t.Fatalf("%s/%s: direction", name, loc)
			}
		}
	}
}

func TestHTMLEscapesBrand(t *testing.T) {
	_, _, html, err := Render("verify", Data{AppName: `<script>x</script>`, Domain: "d", Link: "https://d/x"})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(html, "<script>x</script>") {
		t.Fatal("brand not escaped")
	}
	_, _, html, _ = Render("verify", Data{AppName: "a", Domain: "d", Link: "javascript:alert(1)"})
	if strings.Contains(html, `href="javascript:`) {
		t.Fatal("unsafe link scheme kept")
	}
}

func TestBuildMIME(t *testing.T) {
	from, _ := mail.ParseAddress("2Tell <no-reply@example.test>")
	to, _ := mail.ParseAddress("customer@example.test")
	raw, err := Build(from, to, Message{Subject: "تأیید ایمیل", Text: "سلام", HTML: "<p>سلام</p>"})
	if err != nil {
		t.Fatal(err)
	}
	m, err := mail.ReadMessage(strings.NewReader(string(raw)))
	if err != nil {
		t.Fatal(err)
	}
	dec := new(mime_dec)
	if s, _ := dec.subject(m.Header.Get("Subject")); s != "تأیید ایمیل" {
		t.Fatalf("subject %q", s)
	}
	if !strings.HasPrefix(m.Header.Get("Content-Type"), "multipart/alternative") {
		t.Fatal("content type")
	}
	if _, err := Build(from, to, Message{Subject: "a\r\nBcc: x@y"}); err == nil {
		t.Fatal("header injection accepted")
	}
}
