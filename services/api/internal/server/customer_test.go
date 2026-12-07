package server_test

import (
	"bytes"
	"context"
	"net/http"
	"regexp"
	"strings"
	"testing"
	"time"
)

var tokenRe = regexp.MustCompile(`#t=([A-Za-z0-9_-]{20,})`)

const custPW = "a customer passphrase 1"

// mailToken delivers the outbox and returns the token of the newest message to `to` with the given template word.
func (e *env) mailToken(t *testing.T, to, contains string) string {
	t.Helper()
	if _, err := e.srv.DeliverMail(context.Background()); err != nil {
		t.Fatal(err)
	}
	m, ok := e.mail.Last(to)
	if !ok {
		t.Fatalf("no mail to %s", to)
	}
	if !strings.Contains(m.Subject, contains) {
		t.Fatalf("last mail to %s is %q, want %q", to, m.Subject, contains)
	}
	mm := tokenRe.FindStringSubmatch(m.Text)
	if mm == nil {
		t.Fatalf("no link in %q", m.Text)
	}
	return mm[1]
}

func (e *env) legal(t *testing.T) (string, string) {
	var v map[string]any
	(&client{t: t, e: e}).req("GET", "/v1/public/legal", nil, nil).decode(t, &v)
	return v["terms_version"].(string), v["privacy_version"].(string)
}

func (e *env) signupVerified(t *testing.T, email string) {
	t.Helper()
	tv, pv := e.legal(t)
	anon := &client{t: t, e: e}
	e.clk.add(13 * time.Second)
	r := anon.req("POST", "/v1/customer/signup", map[string]any{"email": email, "password": custPW,
		"accept_terms_version": tv, "accept_privacy_version": pv}, nil)
	if r.Code != 202 {
		t.Fatalf("signup: %d %s", r.Code, r.Body)
	}
	tok := e.mailToken(t, email, "تأیید")
	if r := anon.req("POST", "/v1/customer/verify", map[string]string{"token": tok}, nil); r.Code != 200 {
		t.Fatalf("verify: %d %s", r.Code, r.Body)
	}
}

type appSession struct {
	access, refresh string
}

func (e *env) appLogin(t *testing.T, email, pw, inst string) (appSession, resp) {
	t.Helper()
	e.clk.add(13 * time.Second)
	r := (&client{t: t, e: e}).req("POST", "/v1/customer/login", map[string]string{"email": email, "password": pw,
		"client": "app", "installation_id": inst}, nil)
	var out struct {
		Tokens struct {
			AccessToken  string `json:"access_token"`
			RefreshToken string `json:"refresh_token"`
		} `json:"tokens"`
	}
	if r.Code == 200 {
		r.decode(t, &out)
	}
	return appSession{out.Tokens.AccessToken, out.Tokens.RefreshToken}, r
}

// webLogin signs a verified customer in on the website: cookie + CSRF.
func (e *env) webLogin(t *testing.T, email string) *client {
	t.Helper()
	e.clk.add(13 * time.Second)
	r := (&client{t: t, e: e}).req("POST", "/v1/customer/login", map[string]string{"email": email, "password": custPW, "client": "web"}, nil)
	if r.Code != 200 {
		t.Fatalf("web login: %d %s", r.Code, r.Body)
	}
	var lv struct {
		CSRFToken string `json:"csrf_token"`
	}
	r.decode(t, &lv)
	c := &client{t: t, e: e, csrf: lv.CSRFToken}
	for _, ck := range r2cookies(r) {
		if ck.Name == e.cfg.CustomerCookieName() {
			c.cookie = ck
		}
	}
	if c.cookie == nil {
		t.Fatal("no customer cookie")
	}
	return c
}

func bearer(tok string) map[string]string { return map[string]string{"Authorization": "Bearer " + tok} }

func TestCustomerSignupVerifyLogin(t *testing.T) {
	e := setup(t)
	tv, pv := e.legal(t)
	anon := &client{t: t, e: e}
	email := "cust.flow@example.test"
	if r := anon.req("POST", "/v1/customer/signup", map[string]any{"email": email, "password": custPW,
		"accept_terms_version": "old", "accept_privacy_version": pv}, nil); r.Code != 422 {
		t.Fatalf("stale terms accepted: %d", r.Code)
	}
	r := anon.req("POST", "/v1/customer/signup", map[string]any{"email": email, "password": custPW, "locale": "fa",
		"accept_terms_version": tv, "accept_privacy_version": pv}, nil)
	if r.Code != 202 {
		t.Fatalf("signup: %d %s", r.Code, r.Body)
	}
	first := r.Body
	if n := e.one(t, `SELECT count(*)::text FROM customer_consents c JOIN customer_accounts a ON a.id = c.account_id
		WHERE a.email = $1`, email); n != "2" {
		t.Fatalf("consents %s", n)
	}
	tok := e.mailToken(t, email, "تأیید ایمیل")
	// Not verified yet: sign-in refused with a specific code (only after the right password).
	if _, r := e.appLogin(t, email, custPW, "0b5c7a2e-1f4d-4e6a-9b3c-2d1e0f9a8b7c"); r.errCode() != "email_unverified" {
		t.Fatalf("unverified login: %d %s", r.Code, r.Body)
	}
	if r := anon.req("POST", "/v1/customer/verify", map[string]string{"token": tok}, nil); r.Code != 200 {
		t.Fatalf("verify: %d %s", r.Code, r.Body)
	}
	if r := anon.req("POST", "/v1/customer/verify", map[string]string{"token": tok}, nil); r.Code != 404 {
		t.Fatalf("token reused: %d", r.Code)
	}
	// A second sign-up with the same (now verified) email: same answer, the owner gets a notice instead.
	e.clk.add(13 * time.Second)
	r = anon.req("POST", "/v1/customer/signup", map[string]any{"email": email, "password": "another passphrase 2",
		"accept_terms_version": tv, "accept_privacy_version": pv}, nil)
	if r.Code != 202 || !bytes.Equal(r.Body, first) {
		t.Fatalf("existing email answered differently: %d %s", r.Code, r.Body)
	}
	e.srv.DeliverMail(context.Background()) //nolint:errcheck
	if m, _ := e.mail.Last(email); !strings.Contains(m.Subject, "تلاش برای ساخت حساب") {
		t.Fatalf("no notice to the owner: %q", m.Subject)
	}
	if !strings.Contains(e.one(t, `SELECT html_body FROM mail_outbox ORDER BY id DESC LIMIT 1`), "") {
		t.Fatal("unreachable")
	}
	if b := e.one(t, `SELECT text_body || html_body FROM mail_outbox WHERE template = 'verify' AND to_addr = $1 ORDER BY id LIMIT 1`, email); b != "" {
		t.Fatal("sent mail bodies (with single-use links) were kept")
	}
	// Web sign-in: cookie + CSRF.
	web := &client{t: t, e: e}
	r = web.req("POST", "/v1/customer/login", map[string]string{"email": email, "password": custPW, "client": "web"}, nil)
	if r.Code != 200 {
		t.Fatalf("web login: %d %s", r.Code, r.Body)
	}
	var lv struct {
		CSRFToken string `json:"csrf_token"`
	}
	r.decode(t, &lv)
	var ck *http.Cookie
	for _, c := range r2cookies(r) {
		if c.Name == "customer_session" {
			ck = c
		}
	}
	if ck == nil || !ck.HttpOnly {
		t.Fatalf("customer cookie %+v", ck)
	}
	wc := &client{t: t, e: e, cookie: ck}
	if r := wc.req("GET", "/v1/customer/me", nil, nil); r.Code != 200 {
		t.Fatalf("me: %d %s", r.Code, r.Body)
	}
	if r := wc.req("POST", "/v1/customer/logout", nil, nil); r.errCode() != "csrf_failed" {
		t.Fatalf("customer logout without CSRF: %d %s", r.Code, r.Body)
	}
	// The customer cookie opens nothing administrative, and a staff session opens no customer route.
	if r := wc.req("GET", "/v1/admin/accounts", nil, nil); r.Code != 401 {
		t.Fatalf("customer reached admin: %d", r.Code)
	}
	staff := e.signIn(t, "support@example.test")
	if r := staff.req("GET", "/v1/customer/me", nil, nil); r.Code != 401 {
		t.Fatalf("staff reached customer route: %d", r.Code)
	}
	wc.csrf = lv.CSRFToken
	if r := wc.req("POST", "/v1/customer/logout", nil, nil); r.Code != 204 {
		t.Fatalf("logout: %d %s", r.Code, r.Body)
	}
}

func r2cookies(r resp) []*http.Cookie {
	h := http.Header{}
	for _, v := range r.Hdr.Values("Set-Cookie") {
		h.Add("Set-Cookie", v)
	}
	return (&http.Response{Header: h}).Cookies()
}

func TestCustomerEnumerationAndResend(t *testing.T) {
	e := setup(t)
	anon := &client{t: t, e: e}
	e.signupVerified(t, "cust.enum@example.test")
	a := anon.req("POST", "/v1/customer/login", map[string]string{"email": "nobody.here@example.test", "password": "wrong password 123", "client": "web"}, nil)
	b := anon.req("POST", "/v1/customer/login", map[string]string{"email": "cust.enum@example.test", "password": "wrong password 123", "client": "web"}, nil)
	if a.Code != 401 || !bytes.Equal(a.Body, b.Body) {
		t.Fatalf("login answers differ: %s / %s", a.Body, b.Body)
	}
	for _, path := range []string{"/v1/customer/verify/resend", "/v1/customer/password/reset"} {
		e.clk.add(61 * time.Second)
		x := anon.req("POST", path, map[string]string{"email": "nobody.here@example.test"}, nil)
		y := anon.req("POST", path, map[string]string{"email": "cust.enum@example.test"}, nil)
		if x.Code != 202 || !bytes.Equal(x.Body, y.Body) {
			t.Fatalf("%s answers differ: %d %s / %d %s", path, x.Code, x.Body, y.Code, y.Body)
		}
	}
	if e.mail.Count("nobody.here@example.test") != 0 {
		t.Fatal("mail sent to an unknown address")
	}
	// Resend to an unverified account respects the cooldown.
	tv, pv := e.legal(t)
	e.clk.add(13 * time.Second)
	anon.req("POST", "/v1/customer/signup", map[string]any{"email": "cust.resend@example.test", "password": custPW,
		"accept_terms_version": tv, "accept_privacy_version": pv}, nil)
	anon.req("POST", "/v1/customer/verify/resend", map[string]string{"email": "cust.resend@example.test"}, nil)
	e.srv.DeliverMail(context.Background()) //nolint:errcheck
	if n := e.mail.Count("cust.resend@example.test"); n != 1 {
		t.Fatalf("cooldown: %d mails", n)
	}
	e.clk.add(61 * time.Second)
	anon.req("POST", "/v1/customer/verify/resend", map[string]string{"email": "cust.resend@example.test"}, nil)
	tok := e.mailToken(t, "cust.resend@example.test", "تأیید")
	if r := anon.req("POST", "/v1/customer/verify", map[string]string{"token": tok}, nil); r.Code != 200 {
		t.Fatalf("resent token: %d", r.Code)
	}
}

func TestCustomerAppTokens(t *testing.T) {
	e := setup(t)
	email := "cust.app@example.test"
	e.signupVerified(t, email)
	inst := "3f2a9c1e-7b6d-4a5e-8c9f-0a1b2c3d4e5f"
	if _, r := e.appLogin(t, email, custPW, "not-a-uuid"); r.Code != 422 {
		t.Fatalf("bad installation id: %d", r.Code)
	}
	s1, r := e.appLogin(t, email, custPW, inst)
	if r.Code != 200 || !strings.HasPrefix(s1.access, "at_") || !strings.HasPrefix(s1.refresh, "rt_") {
		t.Fatalf("app login: %d %s", r.Code, r.Body)
	}
	app := &client{t: t, e: e}
	if r := app.req("GET", "/v1/customer/me", nil, bearer(s1.access)); r.Code != 200 {
		t.Fatalf("me with bearer: %d %s", r.Code, r.Body)
	}
	// A bearer request needs no CSRF token (no ambient credential).
	if r := app.req("POST", "/v1/customer/locale", map[string]string{"locale": "en"}, bearer(s1.access)); r.Code != 204 {
		t.Fatalf("bearer POST: %d %s", r.Code, r.Body)
	}
	if r := app.req("POST", "/v1/customer/token/refresh", map[string]string{"refresh_token": s1.refresh,
		"installation_id": "11111111-1111-4111-8111-111111111111"}, nil); r.Code != 401 {
		t.Fatalf("refresh from another installation: %d", r.Code)
	}
	r = app.req("POST", "/v1/customer/token/refresh", map[string]string{"refresh_token": s1.refresh, "installation_id": inst}, nil)
	if r.Code != 200 {
		t.Fatalf("refresh: %d %s", r.Code, r.Body)
	}
	var rv struct {
		Tokens struct {
			AccessToken  string `json:"access_token"`
			RefreshToken string `json:"refresh_token"`
		} `json:"tokens"`
	}
	r.decode(t, &rv)
	if r := app.req("GET", "/v1/customer/me", nil, bearer(s1.access)); r.Code != 401 {
		t.Fatalf("old access token still valid: %d", r.Code)
	}
	if r := app.req("GET", "/v1/customer/me", nil, bearer(rv.Tokens.AccessToken)); r.Code != 200 {
		t.Fatalf("new access token: %d", r.Code)
	}
	// Access tokens live 15 minutes.
	e.clk.add(16 * time.Minute)
	if r := app.req("GET", "/v1/customer/me", nil, bearer(rv.Tokens.AccessToken)); r.Code != 401 {
		t.Fatalf("expired access token accepted: %d", r.Code)
	}
	// Replaying the rotated-away refresh token revokes the whole session (the current refresh token too).
	if r := app.req("POST", "/v1/customer/token/refresh", map[string]string{"refresh_token": s1.refresh, "installation_id": inst}, nil); r.Code != 401 {
		t.Fatalf("reused refresh accepted: %d", r.Code)
	}
	if r := app.req("POST", "/v1/customer/token/refresh", map[string]string{"refresh_token": rv.Tokens.RefreshToken, "installation_id": inst}, nil); r.Code != 401 {
		t.Fatalf("session survived refresh reuse: %d %s", r.Code, r.Body)
	}
}

func TestCustomerResetEmailChangeDeletion(t *testing.T) {
	e := setup(t)
	email := "cust.life@example.test"
	e.signupVerified(t, email)
	inst := "5a6b7c8d-9e0f-4a1b-8c2d-3e4f5a6b7c8d"
	s1, _ := e.appLogin(t, email, custPW, inst)
	anon := &client{t: t, e: e}
	app := &client{t: t, e: e}
	// Password reset ends every session.
	e.clk.add(61 * time.Second)
	anon.req("POST", "/v1/customer/password/reset", map[string]string{"email": email}, nil)
	tok := e.mailToken(t, email, "بازنشانی")
	if r := anon.req("POST", "/v1/customer/password/reset/finish", map[string]string{"token": tok, "password": "short"}, nil); r.Code != 422 {
		t.Fatalf("weak password: %d", r.Code)
	}
	if r := anon.req("POST", "/v1/customer/password/reset/finish", map[string]string{"token": tok, "password": "new customer passphrase 9"}, nil); r.Code != 200 {
		t.Fatalf("reset: %d %s", r.Code, r.Body)
	}
	if r := app.req("GET", "/v1/customer/me", nil, bearer(s1.access)); r.Code != 401 {
		t.Fatalf("session survived reset: %d", r.Code)
	}
	if r := anon.req("POST", "/v1/customer/password/reset/finish", map[string]string{"token": tok, "password": "new customer passphrase 9"}, nil); r.Code != 404 {
		t.Fatalf("reset token reused: %d", r.Code)
	}
	s2, r := e.appLogin(t, email, "new customer passphrase 9", inst)
	if r.Code != 200 {
		t.Fatalf("login after reset: %d %s", r.Code, r.Body)
	}
	// Email change: the current password is needed; the link goes to the new address.
	if r := app.req("POST", "/v1/customer/email", map[string]string{"new_email": "cust.life2@example.test", "password": "wrong"}, bearer(s2.access)); r.Code != 401 {
		t.Fatalf("email change without password: %d", r.Code)
	}
	if r := app.req("POST", "/v1/customer/email", map[string]string{"new_email": "cust.life2@example.test", "password": "new customer passphrase 9"}, bearer(s2.access)); r.Code != 202 {
		t.Fatalf("email change: %d %s", r.Code, r.Body)
	}
	tok = e.mailToken(t, "cust.life2@example.test", "ایمیل تازه")
	if r := anon.req("POST", "/v1/customer/verify", map[string]string{"token": tok}, nil); r.Code != 200 {
		t.Fatalf("confirm change: %d %s", r.Code, r.Body)
	}
	var me struct {
		Account struct {
			Email string `json:"email"`
		} `json:"account"`
	}
	app.req("GET", "/v1/customer/me", nil, bearer(s2.access)).decode(t, &me)
	if me.Account.Email != "cust.life2@example.test" {
		t.Fatalf("email after change %q", me.Account.Email)
	}
	// Deletion with a grace period, cancellable; then the job anonymises.
	if r := app.req("POST", "/v1/customer/deletion", map[string]string{"password": "new customer passphrase 9"}, bearer(s2.access)); r.Code != 200 {
		t.Fatalf("deletion: %d %s", r.Code, r.Body)
	}
	if r := app.req("POST", "/v1/customer/deletion/cancel", nil, bearer(s2.access)); r.Code != 204 {
		t.Fatalf("cancel: %d %s", r.Code, r.Body)
	}
	app.req("POST", "/v1/customer/deletion", map[string]string{"password": "new customer passphrase 9"}, bearer(s2.access))
	if n, _ := e.srv.ProcessDeletions(context.Background()); n != 0 {
		t.Fatal("deleted before the grace period")
	}
	e.clk.add(15 * 24 * time.Hour)
	if n, err := e.srv.ProcessDeletions(context.Background()); err != nil || n < 1 {
		t.Fatalf("deletion job: %d %v", n, err)
	}
	if st := e.one(t, `SELECT status || ' ' || email FROM customer_accounts WHERE email LIKE 'deleted-%' AND deleted_at IS NOT NULL ORDER BY deleted_at DESC LIMIT 1`); !strings.HasPrefix(st, "DELETED deleted-") {
		t.Fatalf("not anonymised: %s", st)
	}
	if _, r := e.appLogin(t, "cust.life2@example.test", "new customer passphrase 9", inst); r.Code != 401 {
		t.Fatalf("deleted account signs in: %d", r.Code)
	}
	e.clk.add(-15 * 24 * time.Hour)
}

func TestCustomerLockout(t *testing.T) {
	e := setup(t)
	email := "cust.lock@example.test"
	e.signupVerified(t, email)
	for i := 0; i < 10; i++ {
		e.clk.add(25 * time.Second) // stay under the per-email rate limit; the lockout is what is tested
		(&client{t: t, e: e}).req("POST", "/v1/customer/login", map[string]string{"email": email, "password": "wrong password 000", "client": "web"}, nil)
	}
	e.clk.add(25 * time.Second)
	if _, r := e.appLogin(t, email, custPW, "6b7c8d9e-0f1a-4b2c-8d3e-4f5a6b7c8d9e"); r.errCode() != "invalid_credentials" {
		t.Fatalf("locked account signed in: %d", r.Code)
	}
}

func refreshOnce(t *testing.T, e *env, refresh, inst string) (resp, string, string) {
	t.Helper()
	r := (&client{t: t, e: e}).req("POST", "/v1/customer/token/refresh", map[string]string{"refresh_token": refresh, "installation_id": inst}, nil)
	var v struct {
		Tokens struct {
			AccessToken  string `json:"access_token"`
			RefreshToken string `json:"refresh_token"`
		} `json:"tokens"`
	}
	if r.Code == 200 {
		r.decode(t, &v)
	}
	return r, v.Tokens.AccessToken, v.Tokens.RefreshToken
}

// A lost refresh answer (or an HTTP retry) must not end the session: the immediately previous refresh token is
// accepted once within 60 s. Anything else stays reuse and revokes the session.
func TestCustomerRefreshGrace(t *testing.T) {
	e := setup(t)
	email := "cust.grace@example.test"
	e.signupVerified(t, email)
	inst := "7c8d9e0f-1a2b-4c3d-8e4f-5a6b7c8d9e0f"
	s1, _ := e.appLogin(t, email, custPW, inst)
	// First refresh: the answer is "lost".
	r, _, lostRefresh := refreshOnce(t, e, s1.refresh, inst)
	if r.Code != 200 {
		t.Fatalf("first refresh: %d", r.Code)
	}
	// Retry with the same (previous) token within the window: a new pair, once.
	e.clk.add(20 * time.Second)
	r, access2, refresh2 := refreshOnce(t, e, s1.refresh, inst)
	if r.Code != 200 {
		t.Fatalf("grace retry refused: %d %s", r.Code, r.Body)
	}
	if r := (&client{t: t, e: e}).req("GET", "/v1/customer/me", nil, bearer(access2)); r.Code != 200 {
		t.Fatalf("grace access token: %d", r.Code)
	}
	// The normal chain continues from the grace pair.
	r, _, refresh3 := refreshOnce(t, e, refresh2, inst)
	if r.Code != 200 || refresh3 == "" {
		t.Fatalf("refresh after grace: %d", r.Code)
	}
	// The pair from the lost answer was discarded; presenting it now is reuse: the session ends.
	if r, _, _ := refreshOnce(t, e, lostRefresh, inst); r.Code != 401 {
		t.Fatalf("discarded refresh accepted: %d", r.Code)
	}
	if r, _, _ := refreshOnce(t, e, refresh3, inst); r.Code != 401 {
		t.Fatalf("session survived reuse: %d", r.Code)
	}

	// A second grace use, and a use after the window, both revoke.
	s2, _ := e.appLogin(t, email, custPW, inst)
	refreshOnce(t, e, s2.refresh, inst)
	refreshOnce(t, e, s2.refresh, inst) // grace, once
	if r, _, _ := refreshOnce(t, e, s2.refresh, inst); r.Code != 401 {
		t.Fatalf("second grace use accepted: %d", r.Code)
	}
	s3, _ := e.appLogin(t, email, custPW, inst)
	r, _, cur := refreshOnce(t, e, s3.refresh, inst)
	if r.Code != 200 {
		t.Fatal("refresh")
	}
	e.clk.add(61 * time.Second)
	if r, _, _ := refreshOnce(t, e, s3.refresh, inst); r.Code != 401 {
		t.Fatalf("previous token accepted after the window: %d", r.Code)
	}
	if r, _, _ := refreshOnce(t, e, cur, inst); r.Code != 401 {
		t.Fatalf("session survived a late replay: %d", r.Code)
	}
	// The grace path still checks the installation id.
	s4, _ := e.appLogin(t, email, custPW, inst)
	refreshOnce(t, e, s4.refresh, inst)
	if r, _, _ := refreshOnce(t, e, s4.refresh, "22222222-2222-4222-8222-222222222222"); r.Code != 401 {
		t.Fatalf("grace from another installation: %d", r.Code)
	}
}
