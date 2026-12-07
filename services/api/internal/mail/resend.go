package mail

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/mail"
	"strings"
	"time"
)

// Outcome classes shown to the super admin (never the provider's raw text, which may echo addresses).
const (
	ClassSent              = "sent"
	ClassHeld              = "held"
	ClassAuthFailed        = "auth_failed"
	ClassDomainNotVerified = "domain_not_verified"
	ClassRateLimited       = "rate_limited"
	ClassInvalidRequest    = "invalid_request"
	ClassUnavailable       = "unavailable"
)

// Error is a classified send failure. Retryable ones (rate_limited, unavailable, held) are tried again with
// back-off; the others stop, because the same request would fail the same way.
type Error struct {
	Class     string
	Retryable bool
	Detail    string // short, for the outbox's last_error; never contains a credential
}

func (e *Error) Error() string { return e.Class + ": " + e.Detail }

// Classify returns the class and whether to retry, for any error a Sender returns.
func Classify(err error) (class string, retryable bool) {
	if err == nil {
		return ClassSent, false
	}
	var me *Error
	if errors.As(err, &me) {
		return me.Class, me.Retryable
	}
	return ClassUnavailable, true // network and unknown errors: try again later
}

// ResendAPI is Resend's documented email API host (https://resend.com/docs/api-reference/emails/send-email).
const ResendAPI = "https://api.resend.com"

// Resend sends through Resend's HTTPS email API: POST /emails with a Bearer API key, and the documented
// Idempotency-Key header (https://resend.com/docs/dashboard/emails/idempotency-keys) set to the outbox row's id, so a
// retry after a lost answer is not delivered twice. Only ResendAPI is contacted in production; base is a test seam.
type Resend struct {
	APIKey string
	From   string // "2Tell <no-reply@2tell.app>"
	base   string
	client *http.Client
}

func NewResend(apiKey, from string) Resend {
	return Resend{APIKey: apiKey, From: from, base: ResendAPI, client: &http.Client{Timeout: 20 * time.Second}}
}

// NewResendAt points at another base URL; for tests and the end-to-end fake provider only (the caller refuses it in
// production).
func NewResendAt(base, apiKey, from string) Resend {
	r := NewResend(apiKey, from)
	r.base = strings.TrimRight(base, "/")
	return r
}

func (Resend) Name() string { return "resend" }

func (r Resend) Send(ctx context.Context, m Message) error {
	if _, err := mail.ParseAddress(r.From); err != nil {
		return &Error{Class: ClassInvalidRequest, Detail: "sender address is not valid"}
	}
	if _, err := mail.ParseAddress(m.To); err != nil {
		return &Error{Class: ClassInvalidRequest, Detail: "recipient address is not valid"}
	}
	body, err := json.Marshal(map[string]any{"from": r.From, "to": []string{m.To}, "subject": m.Subject,
		"text": m.Text, "html": m.HTML})
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, r.base+"/emails", bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+r.APIKey)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "panel-mailer")
	if m.ID != "" {
		req.Header.Set("Idempotency-Key", "outbox-"+m.ID)
	}
	resp, err := r.client.Do(req)
	if err != nil {
		var ne net.Error
		if errors.As(err, &ne) && ne.Timeout() {
			return &Error{Class: ClassUnavailable, Retryable: true, Detail: "timeout"}
		}
		return &Error{Class: ClassUnavailable, Retryable: true, Detail: "connection failed"}
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 8<<10))
	if resp.StatusCode >= 200 && resp.StatusCode < 300 {
		return nil
	}
	var e struct {
		Name    string `json:"name"`
		Message string `json:"message"`
	}
	json.Unmarshal(raw, &e) //nolint:errcheck
	return classifyResend(resp.StatusCode, e.Name, e.Message)
}

// classifyResend maps Resend's documented error responses
// (https://resend.com/docs/api-reference/errors) to classes.
func classifyResend(status int, name, msg string) error {
	n := strings.ToLower(name + " " + msg)
	detail := fmt.Sprintf("HTTP %d %s", status, name)
	switch {
	case status == 429:
		return &Error{Class: ClassRateLimited, Retryable: true, Detail: detail}
	case status >= 500:
		return &Error{Class: ClassUnavailable, Retryable: true, Detail: detail}
	case strings.Contains(n, "domain") && (strings.Contains(n, "verif") || strings.Contains(n, "not_found")):
		return &Error{Class: ClassDomainNotVerified, Detail: detail}
	case status == 401 || status == 403 || strings.Contains(n, "api_key") || strings.Contains(n, "api key"):
		return &Error{Class: ClassAuthFailed, Detail: detail}
	case status == 409 && strings.Contains(n, "idempot"):
		// The same idempotency key with a different body, or one still being processed: do not send again.
		return &Error{Class: ClassInvalidRequest, Detail: detail}
	default:
		return &Error{Class: ClassInvalidRequest, Detail: detail}
	}
}
