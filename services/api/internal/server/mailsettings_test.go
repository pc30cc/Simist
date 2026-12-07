package server_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeResendServer stands in for Resend's API in tests (configured through RESEND_API_BASE, refused in production).
type fakeResendServer struct {
	mu     sync.Mutex
	srv    *httptest.Server
	status int
	reply  string
	got    []fakeResendCall
}

type fakeResendCall struct {
	Auth, Idem string
	To         []string
	From       string
}

var fakeResend = newFakeResend()

func newFakeResend() *fakeResendServer {
	f := &fakeResendServer{status: 200, reply: `{"id":"fake"}`}
	f.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			From string   `json:"from"`
			To   []string `json:"to"`
		}
		json.NewDecoder(r.Body).Decode(&b) //nolint:errcheck
		f.mu.Lock()
		f.got = append(f.got, fakeResendCall{r.Header.Get("Authorization"), r.Header.Get("Idempotency-Key"), b.To, b.From})
		st, rp := f.status, f.reply
		f.mu.Unlock()
		w.WriteHeader(st)
		w.Write([]byte(rp)) //nolint:errcheck
	}))
	return f
}

func (f *fakeResendServer) URL() string { return f.srv.URL }
func (f *fakeResendServer) set(status int, reply string) {
	f.mu.Lock()
	f.status, f.reply = status, reply
	f.mu.Unlock()
}
func (f *fakeResendServer) last() fakeResendCall {
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.got) == 0 {
		return fakeResendCall{}
	}
	return f.got[len(f.got)-1]
}

func TestMailSettingsResend(t *testing.T) {
	e := setup(t)
	t.Cleanup(func() {
		fakeResend.set(200, `{"id":"fake"}`)
		// Back to "not set": the other tests read mail from the in-memory sender.
		if _, err := e.pool.Exec(context.Background(), `UPDATE mail_settings SET provider = 'hold', updated_by = NULL,
			resend_key_enc = NULL, smtp_password_enc = NULL WHERE id = 1`); err != nil {
			t.Error(err)
		}
	})
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	fin := e.signIn(t, "finance@example.test")
	if r := fin.req("GET", "/v1/admin/mail-settings", nil, nil); r.errCode() != "forbidden" {
		t.Fatalf("finance reads mail settings: %d", r.Code)
	}
	put := func(body map[string]any) resp { return sa.req("PUT", "/v1/admin/mail-settings", body, nil) }
	if r := put(map[string]any{"provider": "resend", "from_address": "no-reply@2tell.app", "reason": "test"}); r.Code != 422 {
		t.Fatalf("resend without a key: %d %s", r.Code, r.Body)
	}
	if r := put(map[string]any{"provider": "resend", "from_address": "no-reply@2tell.app", "resend_api_key": "sk_wrong_form",
		"reason": "test"}); r.Code != 422 {
		t.Fatalf("bad key form: %d", r.Code)
	}
	const key = "re_TESTKEY_0123456789abcdef"
	r := put(map[string]any{"provider": "resend", "from_address": "no-reply@2tell.app", "from_name": "2Tell",
		"resend_api_key": key, "reason": "owner chose Resend"})
	if r.Code != 200 {
		t.Fatalf("save: %d %s", r.Code, r.Body)
	}
	var v map[string]any
	r.decode(t, &v)
	if strings.Contains(string(r.Body), key) || v["resend_api_key_set"] != true || v["effective"] != "resend" || v["effective_from"] != "panel" {
		t.Fatalf("view %s", r.Body)
	}
	// The key is never stored, audited or returned in clear.
	for _, q := range []string{
		`SELECT count(*)::text FROM mail_settings WHERE position(convert_to($1, 'UTF8') in resend_key_enc) > 0`,
		`SELECT count(*)::text FROM audit_events WHERE coalesce(after::text, '') || coalesce(before::text, '') LIKE '%' || $1 || '%'`,
		`SELECT count(*)::text FROM idempotency_keys WHERE position(convert_to($1, 'UTF8') in coalesce(response, ''::bytea)) > 0`,
	} {
		if n := e.one(t, q, key); n != "0" {
			t.Fatalf("key found in clear: %s", q)
		}
	}
	if g := sa.req("GET", "/v1/admin/mail-settings", nil, nil); strings.Contains(string(g.Body), key) {
		t.Fatal("GET returns the key")
	}
	// Test email: outcome class only; the provider sees the key and the sender.
	test := func() string {
		var o struct {
			Result string `json:"result"`
		}
		sa.req("POST", "/v1/admin/mail-settings/test", map[string]string{"to": "owner@example.test"}, nil).decode(t, &o)
		return o.Result
	}
	if got := test(); got != "sent" {
		t.Fatalf("test email: %s", got)
	}
	if c := fakeResend.last(); c.Auth != "Bearer "+key || c.From != "2Tell <no-reply@2tell.app>" || len(c.To) != 1 || c.To[0] != "owner@example.test" {
		t.Fatalf("provider saw %+v", c)
	}
	fakeResend.set(403, `{"name":"validation_error","message":"The 2tell.app domain is not verified."}`)
	if got := test(); got != "domain_not_verified" {
		t.Fatalf("unverified domain: %s", got)
	}
	fakeResend.set(401, `{"name":"invalid_api_key","message":"API key is invalid"}`)
	if got := test(); got != "auth_failed" {
		t.Fatalf("bad key: %s", got)
	}
	// Outbox: a sign-up's mail goes through Resend with the outbox id as idempotency key; a permanent refusal stops it.
	fakeResend.set(200, `{"id":"fake"}`)
	signup := func(email string) {
		tv, pv := e.legal(t)
		e.clk.add(13 * time.Second)
		if r := (&client{t: t, e: e}).req("POST", "/v1/customer/signup", map[string]any{"email": email, "password": custPW,
			"accept_terms_version": tv, "accept_privacy_version": pv}, nil); r.Code != 202 {
			t.Fatalf("signup: %d %s", r.Code, r.Body)
		}
		e.srv.DeliverMail(context.Background()) //nolint:errcheck
	}
	signup("resend.user@example.test")
	if c := fakeResend.last(); !strings.HasPrefix(c.Idem, "outbox-") || c.To[0] != "resend.user@example.test" {
		t.Fatalf("outbox send %+v", c)
	}
	fakeResend.set(401, `{"name":"invalid_api_key","message":"API key is invalid"}`)
	signup("resend.fail@example.test")
	e.srv.DeliverMail(context.Background()) //nolint:errcheck
	if got := e.one(t, `SELECT failed_class || ' ' || attempts::text || ' ' || length(text_body)::text FROM mail_outbox WHERE to_addr = 'resend.fail@example.test'`); got != "auth_failed 1 0" {
		t.Fatalf("permanent failure handling: %q", got)
	}
	// Remove the key: the provider falls back to hold and the key is gone.
	if r := sa.req("POST", "/v1/admin/mail-settings/remove-secret", map[string]string{"secret": "resend_api_key", "reason": "rotate"}, nil); r.Code != 200 {
		t.Fatalf("remove: %d %s", r.Code, r.Body)
	}
	if got := e.one(t, `SELECT provider || ' ' || (resend_key_enc IS NULL)::text FROM mail_settings`); got != "hold true" {
		t.Fatalf("after remove: %s", got)
	}
	if got := test(); got != "held" {
		t.Fatalf("test while on hold: %s", got)
	}
}
