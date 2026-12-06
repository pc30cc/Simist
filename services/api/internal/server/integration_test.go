package server_test

// Integration tests against a real PostgreSQL. Set TEST_DATABASE_URL to a server where the user may CREATE
// DATABASE (e.g. postgres://postgres@127.0.0.1:5432/postgres?sslmode=disable); each run uses a fresh database.
// Without it the tests are skipped, unless REQUIRE_DB=1 (CI), which turns the skip into a failure.

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pc30cc/simist/services/api/internal/authz"
	"github.com/pc30cc/simist/services/api/internal/config"
	"github.com/pc30cc/simist/services/api/internal/db"
	"github.com/pc30cc/simist/services/api/internal/mail"
	"github.com/pc30cc/simist/services/api/internal/security"
	"github.com/pc30cc/simist/services/api/internal/seed"
	"github.com/pc30cc/simist/services/api/internal/server"
)

type env struct {
	pool   *pgxpool.Pool
	srv    *server.Server
	h      http.Handler
	clk    *clock
	logins map[string]seed.Login // by email
	cfg    config.Config
	mail   *mail.Memory
}

type clock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *clock) now() time.Time { c.mu.Lock(); defer c.mu.Unlock(); return c.t }
func (c *clock) add(d time.Duration) {
	c.mu.Lock()
	c.t = c.t.Add(d)
	c.mu.Unlock()
}

var (
	shared     *env
	sharedOnce sync.Once
	sharedErr  error
)

func key() []byte {
	b := make([]byte, 32)
	rand.Read(b) //nolint:errcheck
	return b
}

func setup(t *testing.T) *env {
	t.Helper()
	admin := os.Getenv("TEST_DATABASE_URL")
	if admin == "" {
		if os.Getenv("REQUIRE_DB") == "1" {
			t.Fatal("TEST_DATABASE_URL is required (REQUIRE_DB=1)")
		}
		t.Skip("TEST_DATABASE_URL not set")
	}
	sharedOnce.Do(func() { shared, sharedErr = newEnv(admin) })
	if sharedErr != nil {
		t.Fatal(sharedErr)
	}
	return shared
}

func newEnv(admin string) (*env, error) {
	ctx := context.Background()
	ap, err := pgxpool.New(ctx, admin)
	if err != nil {
		return nil, err
	}
	defer ap.Close()
	nb := make([]byte, 6)
	rand.Read(nb) //nolint:errcheck
	name := "panel_test_" + hex.EncodeToString(nb)
	if _, err := ap.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		return nil, err
	}
	u, _ := url.Parse(admin)
	u.Path = "/" + name
	cfg := config.Config{Mail: config.MailConfig{Mode: "hold"}, Env: "test", DatabaseURL: u.String(), DBMaxConns: 8, AppName: "2Tell",
		PublicDomain: "2tell.webyar.app", CookieSecure: false, DataKey: key(), SessionKey: key(),
		SessionIdle: 30 * time.Minute, SessionAbsolute: 12 * time.Hour, ReauthWindow: 10 * time.Minute}
	pool, err := db.Open(ctx, cfg.DatabaseURL, cfg.DBMaxConns)
	if err != nil {
		return nil, err
	}
	if _, err := db.Migrate(ctx, pool); err != nil {
		return nil, err
	}
	out := filepath.Join(os.TempDir(), name+".json")
	defer os.Remove(out)
	quiet := slog.New(slog.NewTextHandler(io.Discard, nil))
	if err := seed.Run(ctx, cfg, pool, quiet, out); err != nil {
		return nil, fmt.Errorf("seed: %w", err)
	}
	b, err := os.ReadFile(out)
	if err != nil {
		return nil, err
	}
	var f struct {
		Logins []seed.Login `json:"logins"`
	}
	if err := json.Unmarshal(b, &f); err != nil {
		return nil, err
	}
	// Start well after the seed's fast clock so no TOTP step is reused.
	clk := &clock{t: time.Now().Add(2 * time.Hour)}
	mem := &mail.Memory{}
	srvLog := quiet
	if os.Getenv("TEST_LOG") == "1" {
		srvLog = slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelError}))
	}
	srv, err := server.New(cfg, pool, srvLog, server.WithClock(clk.now), server.WithMailer(mem))
	if err != nil {
		return nil, err
	}
	e := &env{pool: pool, srv: srv, h: srv.Handler(), clk: clk, logins: map[string]seed.Login{}, cfg: cfg, mail: mem}
	for _, l := range f.Logins {
		e.logins[l.Email] = l
	}
	return e, nil
}

type client struct {
	t      *testing.T
	e      *env
	login  seed.Login
	cookie *http.Cookie
	csrf   string
	origin string
}

type resp struct {
	Code int
	Body []byte
	Hdr  http.Header
}

func (r resp) errCode() string {
	var v struct {
		Error struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	json.Unmarshal(r.Body, &v) //nolint:errcheck
	return v.Error.Code
}

func (r resp) decode(t *testing.T, v any) {
	t.Helper()
	if err := json.Unmarshal(r.Body, v); err != nil {
		t.Fatalf("decode %s: %v", r.Body, err)
	}
}

func (c *client) req(method, path string, body any, hdr map[string]string) resp {
	c.t.Helper()
	var rd io.Reader
	if s, ok := body.(string); ok {
		rd = strings.NewReader(s)
	} else if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	r := httptest.NewRequest(method, path, rd)
	r.Header.Set("Content-Type", "application/json")
	if c.cookie != nil {
		r.AddCookie(c.cookie)
	}
	if c.csrf != "" {
		r.Header.Set("X-CSRF-Token", c.csrf)
	}
	if c.origin != "" {
		r.Header.Set("Origin", c.origin)
	}
	for k, v := range hdr {
		if v == "" {
			r.Header.Del(k)
		} else {
			r.Header.Set(k, v)
		}
	}
	rec := httptest.NewRecorder()
	c.e.h.ServeHTTP(rec, r)
	for _, ck := range rec.Result().Cookies() {
		if ck.Name == c.e.cfg.CookieName() {
			if ck.MaxAge < 0 {
				c.cookie = nil
			} else {
				c.cookie = ck
			}
		}
	}
	return resp{rec.Code, rec.Body.Bytes(), rec.Header()}
}

func (c *client) code() string {
	c.e.clk.add(31 * time.Second)
	return security.TOTPCodeAt(c.login.TOTPSecret, c.e.clk.now())
}

// signIn performs password + TOTP and returns the client.
func (e *env) signIn(t *testing.T, email string) *client {
	t.Helper()
	l, ok := e.logins[email]
	if !ok {
		t.Fatalf("no seeded login %s", email)
	}
	c := &client{t: t, e: e, login: l}
	r := c.req("POST", "/v1/auth/login", map[string]string{"email": email, "password": l.Password}, nil)
	if r.Code != 200 {
		t.Fatalf("login %s: %d %s", email, r.Code, r.Body)
	}
	var s struct {
		State     string `json:"state"`
		CSRFToken string `json:"csrf_token"`
	}
	r.decode(t, &s)
	c.csrf = s.CSRFToken
	if s.State == "MFA_PENDING" {
		r = c.req("POST", "/v1/auth/mfa/verify", map[string]string{"code": c.code()}, nil)
		if r.Code != 200 {
			t.Fatalf("mfa %s: %d %s", email, r.Code, r.Body)
		}
		r.decode(t, &s)
		c.csrf = s.CSRFToken
	}
	if s.State != "ACTIVE" {
		t.Fatalf("state %s", s.State)
	}
	return c
}

func (c *client) reauth() {
	c.t.Helper()
	body := map[string]string{"password": c.login.Password}
	if c.login.TOTPSecret != "" {
		body["code"] = c.code()
	}
	if r := c.req("POST", "/v1/auth/reauth", body, nil); r.Code != 200 {
		c.t.Fatalf("reauth: %d %s", r.Code, r.Body)
	}
}

var idem int

func ikey() map[string]string {
	idem++
	return map[string]string{"Idempotency-Key": fmt.Sprintf("test-key-%08d", idem)}
}

func (e *env) one(t *testing.T, sql string, args ...any) string {
	t.Helper()
	var s string
	if err := e.pool.QueryRow(context.Background(), sql, args...).Scan(&s); err != nil {
		t.Fatalf("%s: %v", sql, err)
	}
	return s
}

// ---------------------------------------------------------------------------------------------------------------

func TestLoginErrorsAreGenericAndLockout(t *testing.T) {
	e := setup(t)
	c := &client{t: t, e: e}
	unknown := c.req("POST", "/v1/auth/login", map[string]string{"email": "nobody@example.test", "password": "wrong-password-123"}, nil)
	wrong := c.req("POST", "/v1/auth/login", map[string]string{"email": "viewer@example.test", "password": "wrong-password-123"}, nil)
	if unknown.Code != 401 || wrong.Code != 401 || unknown.errCode() != wrong.errCode() || !bytes.Equal(unknown.Body, wrong.Body) {
		t.Fatalf("enumeration: %d %s / %d %s", unknown.Code, unknown.Body, wrong.Code, wrong.Body)
	}
	// Lock a dedicated user so other tests are not affected.
	e.pool.Exec(context.Background(), `INSERT INTO staff_users (email, display_name, role, status, password_hash)
		SELECT 'lockme@example.test', 'Lock test', 'support_readonly', 'ACTIVE', password_hash FROM staff_users
		WHERE email = 'viewer@example.test'`) //nolint:errcheck
	for i := 0; i < 5; i++ {
		e.clk.add(13 * time.Second) // stay under the per-email rate limit
		c.req("POST", "/v1/auth/login", map[string]string{"email": "lockme@example.test", "password": "wrong-password-xyz"}, nil)
	}
	e.clk.add(13 * time.Second)
	r := c.req("POST", "/v1/auth/login", map[string]string{"email": "lockme@example.test", "password": seed.Password}, nil)
	if r.Code != 401 || r.errCode() != "invalid_credentials" {
		t.Fatalf("locked account accepted the right password: %d %s", r.Code, r.Body)
	}
	if n := e.one(t, `SELECT count(*)::text FROM audit_events WHERE action = 'auth.lockout'`); n == "0" {
		t.Fatal("lockout not audited")
	}
	sa := e.signIn(t, "superadmin@example.test")
	id := e.one(t, `SELECT id::text FROM staff_users WHERE email = 'lockme@example.test'`)
	if r := sa.req("POST", "/v1/admin/staff/"+id+"/unlock", map[string]string{"reason": "test unlock"}, nil); r.Code != 200 {
		t.Fatalf("unlock: %d %s", r.Code, r.Body)
	}
	e.clk.add(13 * time.Second)
	r = c.req("POST", "/v1/auth/login", map[string]string{"email": "lockme@example.test", "password": seed.Password}, nil)
	if r.Code != 200 {
		t.Fatalf("after unlock: %d %s", r.Code, r.Body)
	}
}

func TestLoginRateLimit(t *testing.T) {
	e := setup(t)
	c := &client{t: t, e: e}
	limited := false
	for i := 0; i < 8; i++ {
		r := c.req("POST", "/v1/auth/login", map[string]string{"email": "ratelimit@example.test", "password": "whatever-123456"}, nil)
		if r.Code == 429 {
			limited = true
		}
	}
	if !limited {
		t.Fatal("no rate limit on repeated logins for one email")
	}
}

func TestMFAStepAndReplay(t *testing.T) {
	e := setup(t)
	l := e.logins["finance@example.test"]
	c := &client{t: t, e: e, login: l}
	r := c.req("POST", "/v1/auth/login", map[string]string{"email": l.Email, "password": l.Password}, nil)
	var s struct {
		State, CSRFToken string `json:"-"`
	}
	var sv map[string]any
	r.decode(t, &sv)
	if sv["state"] != "MFA_PENDING" {
		t.Fatalf("state %v", sv["state"])
	}
	_ = s
	c.csrf = sv["csrf_token"].(string)
	pre := c.cookie.Value
	if r := c.req("GET", "/v1/admin/dashboard", nil, nil); r.Code != 401 || r.errCode() != "mfa_required" {
		t.Fatalf("full route before MFA: %d %s", r.Code, r.Body)
	}
	if r := c.req("POST", "/v1/auth/mfa/verify", map[string]string{"code": "000000"}, nil); r.Code != 401 {
		t.Fatalf("bad code: %d", r.Code)
	}
	code := c.code()
	r = c.req("POST", "/v1/auth/mfa/verify", map[string]string{"code": code}, nil)
	if r.Code != 200 {
		t.Fatalf("verify: %d %s", r.Code, r.Body)
	}
	if c.cookie.Value == pre {
		t.Fatal("session id not rotated after MFA")
	}
	r.decode(t, &sv)
	c.csrf = sv["csrf_token"].(string)
	// The same code again (re-auth) is a replay.
	if r := c.req("POST", "/v1/auth/reauth", map[string]string{"password": l.Password, "code": code}, nil); r.Code != 401 {
		t.Fatalf("replayed TOTP accepted: %d %s", r.Code, r.Body)
	}
	// The pre-MFA cookie is dead.
	old := &client{t: t, e: e, cookie: &http.Cookie{Name: e.cfg.CookieName(), Value: pre}}
	if r := old.req("GET", "/v1/auth/session", nil, nil); r.Code != 401 {
		t.Fatalf("old session still valid: %d", r.Code)
	}
}

// invite creates a user through the super_admin screen and accepts the link; returns a client with the password.
func (e *env) invite(t *testing.T, sa *client, email, role string) *client {
	t.Helper()
	r := sa.req("POST", "/v1/admin/staff", map[string]any{"email": email, "display_name": "Test", "role": role,
		"reason": "test invite"}, nil)
	if r.Code != 201 {
		t.Fatalf("create staff: %d %s", r.Code, r.Body)
	}
	var cr struct {
		InviteURL string `json:"invite_url"`
	}
	r.decode(t, &cr)
	tok := strings.SplitN(cr.InviteURL, "#t=", 2)[1]
	anon := &client{t: t, e: e}
	if r := anon.req("POST", "/v1/auth/invite/accept", map[string]string{"token": tok, "password": "a long synthetic passphrase"}, nil); r.Code != 204 {
		t.Fatalf("accept: %d %s", r.Code, r.Body)
	}
	return &client{t: t, e: e, login: seed.Login{Email: email, Password: "a long synthetic passphrase"}}
}

func (c *client) loginState() string {
	c.t.Helper()
	c.e.clk.add(13 * time.Second)
	r := c.req("POST", "/v1/auth/login", map[string]string{"email": c.login.Email, "password": c.login.Password}, nil)
	var sv map[string]any
	r.decode(c.t, &sv)
	if tok, ok := sv["csrf_token"].(string); ok {
		c.csrf = tok
	}
	st, _ := sv["state"].(string)
	return st
}

// D24 item 8: two-step login is not required by default; it stays available and can be required by a setting.
func TestMFAOptionalByDefault(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	var st map[string]any
	sa.req("GET", "/v1/admin/settings", nil, nil).decode(t, &st)
	if st["require_mfa"] != false {
		t.Fatalf("require_mfa default %v", st["require_mfa"])
	}
	c := e.invite(t, sa, "nomfa@example.test", "finance")
	if s := c.loginState(); s != "ACTIVE" {
		t.Fatalf("state without policy: %s", s)
	}
	if r := c.req("GET", "/v1/admin/dashboard", nil, nil); r.Code != 200 {
		t.Fatalf("dashboard: %d", r.Code)
	}
	// Re-authentication with the password alone.
	if r := c.req("POST", "/v1/auth/reauth", map[string]string{"password": c.login.Password}, nil); r.Code != 200 {
		t.Fatalf("reauth: %d %s", r.Code, r.Body)
	}
	// Voluntary enrolment from a full session, then the code is asked at every sign-in.
	var setup struct {
		Secret string `json:"secret"`
	}
	c.req("POST", "/v1/auth/mfa/setup", nil, nil).decode(t, &setup)
	c.login.TOTPSecret = setup.Secret
	r := c.req("POST", "/v1/auth/mfa/activate", map[string]string{"code": c.code()}, nil)
	if r.Code != 200 {
		t.Fatalf("activate: %d %s", r.Code, r.Body)
	}
	if s := c.loginState(); s != "MFA_PENDING" {
		t.Fatalf("state after voluntary enrolment: %s", s)
	}
	var sv map[string]any
	c.req("POST", "/v1/auth/mfa/verify", map[string]string{"code": c.code()}, nil).decode(t, &sv)
	c.csrf = sv["csrf_token"].(string)
	if r := c.req("POST", "/v1/auth/mfa/disable", nil, nil); r.Code != 204 {
		t.Fatalf("disable: %d %s", r.Code, r.Body)
	}
	if s := c.loginState(); s != "ACTIVE" {
		t.Fatalf("state after disabling: %s", s)
	}
}

func TestMFAEnrolmentRequiredForAdminRoles(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	if r := sa.req("PATCH", "/v1/admin/settings", map[string]any{"require_mfa": true, "reason": "test policy on"}, nil); r.Code != 200 {
		t.Fatalf("policy on: %d %s", r.Code, r.Body)
	}
	defer sa.req("PATCH", "/v1/admin/settings", map[string]any{"require_mfa": false, "reason": "test policy off"}, nil)
	r := sa.req("POST", "/v1/admin/staff", map[string]any{"email": "newadmin@example.test", "display_name": "New",
		"role": "release_manager", "reason": "test invite"}, nil)
	if r.Code != 201 {
		t.Fatalf("create staff: %d %s", r.Code, r.Body)
	}
	var cr struct {
		InviteURL string `json:"invite_url"`
	}
	r.decode(t, &cr)
	if !strings.HasPrefix(cr.InviteURL, "https://2tell.webyar.app/invite#t=") {
		t.Fatalf("invite url %s", cr.InviteURL)
	}
	tok := strings.SplitN(cr.InviteURL, "#t=", 2)[1]
	anon := &client{t: t, e: e}
	if r := anon.req("POST", "/v1/auth/invite/accept", map[string]string{"token": tok, "password": "short"}, nil); r.Code != 422 {
		t.Fatalf("weak password: %d", r.Code)
	}
	if r := anon.req("POST", "/v1/auth/invite/accept", map[string]string{"token": tok, "password": "a long synthetic passphrase"}, nil); r.Code != 204 {
		t.Fatalf("accept: %d %s", r.Code, r.Body)
	}
	if r := anon.req("POST", "/v1/auth/invite/accept", map[string]string{"token": tok, "password": "a long synthetic passphrase"}, nil); r.Code != 404 {
		t.Fatalf("invite reused: %d", r.Code)
	}
	nc := &client{t: t, e: e, login: seed.Login{Email: "newadmin@example.test", Password: "a long synthetic passphrase"}}
	r = nc.req("POST", "/v1/auth/login", map[string]string{"email": "newadmin@example.test", "password": "a long synthetic passphrase"}, nil)
	var sv map[string]any
	r.decode(t, &sv)
	if sv["state"] != "MFA_ENROLL" {
		t.Fatalf("state %v", sv["state"])
	}
	nc.csrf = sv["csrf_token"].(string)
	if r := nc.req("GET", "/v1/admin/releases", nil, nil); r.errCode() != "mfa_enrollment_required" {
		t.Fatalf("full route before enrolment: %s", r.Body)
	}
	r = nc.req("POST", "/v1/auth/mfa/setup", nil, nil)
	var setup struct {
		Secret string `json:"secret"`
	}
	r.decode(t, &setup)
	nc.login.TOTPSecret = setup.Secret
	r = nc.req("POST", "/v1/auth/mfa/activate", map[string]string{"code": nc.code()}, nil)
	if r.Code != 200 {
		t.Fatalf("activate: %d %s", r.Code, r.Body)
	}
	var act struct {
		RecoveryCodes []string `json:"recovery_codes"`
		Session       struct {
			CSRFToken string `json:"csrf_token"`
		} `json:"session"`
	}
	r.decode(t, &act)
	if len(act.RecoveryCodes) != 10 {
		t.Fatalf("recovery codes %v", act.RecoveryCodes)
	}
	nc.csrf = act.Session.CSRFToken
	if r := nc.req("GET", "/v1/admin/releases", nil, nil); r.Code != 200 {
		t.Fatalf("after enrolment: %d", r.Code)
	}
	// A recovery code works once.
	nc.req("POST", "/v1/auth/logout", nil, nil)
	e.clk.add(13 * time.Second)
	r = nc.req("POST", "/v1/auth/login", map[string]string{"email": "newadmin@example.test", "password": "a long synthetic passphrase"}, nil)
	r.decode(t, &sv)
	nc.csrf = sv["csrf_token"].(string)
	if r := nc.req("POST", "/v1/auth/mfa/verify", map[string]string{"recovery_code": strings.ToLower(act.RecoveryCodes[0])}, nil); r.Code != 200 {
		t.Fatalf("recovery code: %d %s", r.Code, r.Body)
	}
	if n := e.one(t, `SELECT count(*)::text FROM staff_recovery_codes c JOIN staff_users u ON u.id = c.user_id
		WHERE u.email = 'newadmin@example.test' AND c.used_at IS NOT NULL`); n != "1" {
		t.Fatalf("used recovery codes %s", n)
	}
}

func TestCSRFAndOrigin(t *testing.T) {
	e := setup(t)
	c := e.signIn(t, "support@example.test")
	body := map[string]any{"subject": "csrf test case", "category": "other"}
	if r := c.req("POST", "/v1/admin/support/cases", body, map[string]string{"X-CSRF-Token": ""}); r.Code != 403 || r.errCode() != "csrf_failed" {
		t.Fatalf("no token: %d %s", r.Code, r.Body)
	}
	if r := c.req("POST", "/v1/admin/support/cases", body, map[string]string{"X-CSRF-Token": "forged"}); r.errCode() != "csrf_failed" {
		t.Fatalf("forged token: %s", r.Body)
	}
	if r := c.req("POST", "/v1/admin/support/cases", body, map[string]string{"Origin": "https://evil.example"}); r.errCode() != "csrf_failed" {
		t.Fatalf("foreign origin: %s", r.Body)
	}
	if r := c.req("POST", "/v1/admin/support/cases", body, map[string]string{"Sec-Fetch-Site": "cross-site"}); r.errCode() != "csrf_failed" {
		t.Fatalf("cross-site: %s", r.Body)
	}
	if r := c.req("POST", "/v1/admin/support/cases", body, map[string]string{"Origin": "http://example.com"}); r.Code != 201 {
		t.Fatalf("same origin: %d %s", r.Code, r.Body)
	}
	// Login from a foreign origin is refused too (login CSRF).
	anon := &client{t: t, e: e}
	if r := anon.req("POST", "/v1/auth/login", map[string]string{"email": "x@example.test", "password": "y"},
		map[string]string{"Origin": "https://evil.example"}); r.errCode() != "csrf_failed" {
		t.Fatalf("login csrf: %s", r.Body)
	}
}

func TestSecurityHeadersAndCookie(t *testing.T) {
	e := setup(t)
	c := &client{t: t, e: e}
	r := c.req("GET", "/v1/public/branding", nil, nil)
	for k, v := range map[string]string{"X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY",
		"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"} {
		if r.Hdr.Get(k) != v {
			t.Fatalf("%s = %q", k, r.Hdr.Get(k))
		}
	}
	l := e.logins["viewer@example.test"]
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("POST", "/v1/auth/login", strings.NewReader(`{"email":"`+l.Email+`","password":"`+l.Password+`"}`))
	e.h.ServeHTTP(rec, req)
	ck := rec.Result().Cookies()[0]
	if !ck.HttpOnly || ck.SameSite != http.SameSiteStrictMode || ck.Path != "/" || ck.Domain != "" {
		t.Fatalf("cookie flags %+v", ck)
	}
	if r := c.req("POST", "/v1/auth/login", strings.Repeat("x", 2<<20), nil); r.Code != 422 && r.Code != 413 {
		t.Fatalf("oversized body: %d", r.Code)
	}
}

func TestReauthAndSettingsBranding(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	e.clk.add(11 * time.Minute) // the sign-in counts as recent authentication; let it lapse
	sa.req("GET", "/v1/auth/session", nil, nil)
	patch := map[string]any{"app_name": "تل‌دو", "public_domain": "panel.example.org", "reason": "rename test"}
	if r := sa.req("PATCH", "/v1/admin/settings", patch, nil); r.errCode() != "reauth_required" {
		t.Fatalf("without reauth: %d %s", r.Code, r.Body)
	}
	sa.reauth()
	if r := sa.req("PATCH", "/v1/admin/settings", map[string]any{"public_domain": "https://x.org/path", "reason": "bad"}, nil); r.Code != 422 {
		t.Fatalf("bad domain: %d", r.Code)
	}
	if r := sa.req("PATCH", "/v1/admin/settings", map[string]any{"app_name": "<script>", "reason": "bad"}, nil); r.Code != 422 {
		t.Fatalf("bad name: %d", r.Code)
	}
	if r := sa.req("PATCH", "/v1/admin/settings", patch, nil); r.Code != 200 {
		t.Fatalf("patch: %d %s", r.Code, r.Body)
	}
	anon := &client{t: t, e: e}
	var b map[string]any
	anon.req("GET", "/v1/public/branding", nil, nil).decode(t, &b)
	if b["app_name"] != "تل‌دو" || b["public_domain"] != "panel.example.org" {
		t.Fatalf("branding %v", b)
	}
	ih := e.srv.InternalHandler()
	ask := func(d string) int {
		rec := httptest.NewRecorder()
		ih.ServeHTTP(rec, httptest.NewRequest("GET", "/internal/tls-ask?domain="+d, nil))
		return rec.Code
	}
	if ask("panel.example.org") != 200 || ask("2tell.webyar.app") != 200 || ask("evil.example") != 404 {
		t.Fatal("tls ask")
	}
	if r := anon.req("GET", "/internal/tls-ask?domain=panel.example.org", nil, nil); r.Code != 404 {
		t.Fatal("internal route reachable on the public handler")
	}
	// Restore.
	sa.req("PATCH", "/v1/admin/settings", map[string]any{"app_name": "2Tell", "public_domain": "2tell.webyar.app", "reason": "restore"}, nil)
	if n := e.one(t, `SELECT count(*)::text FROM audit_events WHERE action = 'settings.update' AND reason = 'rename test'`); n != "1" {
		t.Fatal("settings change not audited")
	}
}

func TestLastSuperAdminProtected(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	id := e.one(t, `SELECT id::text FROM staff_users WHERE email = 'superadmin@example.test'`)
	if r := sa.req("PATCH", "/v1/admin/staff/"+id, map[string]any{"status": "DISABLED", "reason": "self"}, nil); r.Code != 422 {
		t.Fatalf("self-disable: %d %s", r.Code, r.Body)
	}
}

// TestAuthorizationMatrix: for every role and every permissioned route, a role without the permission gets 403
// "forbidden", and a role with it never does.
func TestAuthorizationMatrix(t *testing.T) {
	e := setup(t)
	emails := map[authz.Role]string{
		authz.SuperAdmin: "superadmin@example.test", authz.Finance: "finance@example.test",
		authz.SupportLicenseLimited: "support@example.test", authz.SupportReadonly: "viewer@example.test",
		authz.ReleaseManager: "release@example.test", authz.ResellerOwner: "owner.alef@example.test",
		authz.ResellerStaff: "staff.alef@example.test",
	}
	zero := "00000000-0000-0000-0000-000000000000"
	for role, email := range emails {
		c := e.signIn(t, email)
		for _, rt := range e.srv.Routes() {
			if rt.Access != server.Full || rt.Perm == "" {
				continue
			}
			path := strings.NewReplacer("{id}", zero, "{grant_id}", zero).Replace(rt.Path)
			r := c.req(rt.Method, path, map[string]any{}, ikey())
			allowed := authz.Allowed(role, rt.Perm)
			got := r.errCode() == "forbidden"
			if got == allowed {
				t.Errorf("%s %s %s: allowed=%v but got %d %s", role, rt.Method, rt.Path, allowed, r.Code, r.Body)
			}
		}
	}
}

func TestUnauthenticatedRefused(t *testing.T) {
	e := setup(t)
	anon := &client{t: t, e: e}
	for _, rt := range e.srv.Routes() {
		if rt.Access == server.Public || rt.Access == server.Internal {
			continue
		}
		r := anon.req(rt.Method, rt.Path, map[string]any{}, nil)
		if r.Code != 401 {
			t.Errorf("%s %s without session: %d", rt.Method, rt.Path, r.Code)
		}
	}
}

func TestResellerIsolation(t *testing.T) {
	e := setup(t)
	a := e.signIn(t, "owner.alef@example.test")
	b := e.signIn(t, "owner.be@example.test")
	ridA := e.one(t, `SELECT reseller_id::text FROM staff_users WHERE email = 'owner.alef@example.test'`)
	var la, lb struct {
		Items []map[string]any `json:"items"`
		Total int              `json:"total"`
	}
	a.req("GET", "/v1/portal/customers?reseller_id="+e.one(t, `SELECT reseller_id::text FROM staff_users WHERE email='owner.be@example.test'`), nil, nil).decode(t, &la)
	b.req("GET", "/v1/portal/customers", nil, nil).decode(t, &lb)
	want := e.one(t, `SELECT count(*)::text FROM referral_attributions WHERE reseller_id = $1`, ridA)
	if fmt.Sprint(la.Total) != want {
		t.Fatalf("reseller A sees %d customers, owns %s (query parameter must be ignored)", la.Total, want)
	}
	for _, it := range la.Items {
		cust := it["customer"].(string)
		if !strings.Contains(cust, "***@") {
			t.Fatalf("unmasked customer %q", cust)
		}
		for k := range it {
			if k == "email" || k == "account_id" || k == "id" {
				t.Fatalf("portal exposes %q", k)
			}
		}
	}
	// The ledger of A holds only A's entries and never account ids.
	var ce struct {
		Items []map[string]any `json:"items"`
	}
	a.req("GET", "/v1/portal/commissions", nil, nil).decode(t, &ce)
	for _, it := range ce.Items {
		if it["reseller_id"] != ridA {
			t.Fatalf("foreign entry %v", it)
		}
		if _, ok := it["account_id"]; ok {
			t.Fatal("account_id exposed to reseller")
		}
	}
	// A cannot smuggle a reseller_id into a registration, and gets the same answer for new and existing emails.
	if r := a.req("POST", "/v1/portal/customers", map[string]any{"email": "x1@example.test", "consent_shown": true,
		"reseller_id": "00000000-0000-0000-0000-000000000000"}, nil); r.Code != 422 {
		t.Fatalf("unknown field accepted: %d", r.Code)
	}
	r1 := a.req("POST", "/v1/portal/customers", map[string]any{"email": "brand.new@example.test", "consent_shown": true}, nil)
	r2 := a.req("POST", "/v1/portal/customers", map[string]any{"email": "customer04@example.test", "consent_shown": true}, nil)
	if r1.Code != 202 || r2.Code != 202 || !bytes.Equal(r1.Body, r2.Body) {
		t.Fatalf("registration reveals existence: %d %s / %d %s", r1.Code, r1.Body, r2.Code, r2.Body)
	}
	if got := e.one(t, `SELECT coalesce((SELECT reseller_id::text FROM referral_attributions ra JOIN customer_accounts c
		ON c.id = ra.account_id WHERE c.email = 'customer04@example.test'), 'none')`); got != "none" {
		t.Fatal("existing customer re-attributed")
	}
	if r := a.req("POST", "/v1/portal/customers", map[string]any{"email": "noconsent@example.test", "consent_shown": false}, nil); r.Code != 422 {
		t.Fatalf("registration without consent: %d", r.Code)
	}
	// Staff cannot see finance.
	st := e.signIn(t, "staff.alef@example.test")
	if r := st.req("GET", "/v1/portal/statement.csv", nil, nil); r.errCode() != "forbidden" {
		t.Fatalf("staff statement: %d", r.Code)
	}
	var ov map[string]any
	st.req("GET", "/v1/portal/overview", nil, nil).decode(t, &ov)
	if _, ok := ov["balances"]; ok {
		t.Fatal("reseller_staff sees balances")
	}
	// Statement CSV is the caller's own, masked and formula-safe.
	r := a.req("GET", "/v1/portal/statement.csv", nil, nil)
	if r.Code != 200 || !strings.HasPrefix(r.Hdr.Get("Content-Type"), "text/csv") || strings.Contains(string(r.Body), "@example.test,") && !strings.Contains(string(r.Body), "***@") {
		t.Fatalf("statement: %d %s", r.Code, r.Body)
	}
	// A suspended reseller loses access at once.
	sa := e.signIn(t, "superadmin@example.test")
	ridB := e.one(t, `SELECT reseller_id::text FROM staff_users WHERE email = 'owner.be@example.test'`)
	if r := sa.req("PATCH", "/v1/admin/resellers/"+ridB, map[string]any{"status": "SUSPENDED", "reason": "test suspension"}, nil); r.Code != 200 {
		t.Fatalf("suspend: %d %s", r.Code, r.Body)
	}
	if r := b.req("GET", "/v1/portal/overview", nil, nil); r.Code != 401 && r.Code != 403 {
		t.Fatalf("suspended reseller still in: %d", r.Code)
	}
	sa.req("PATCH", "/v1/admin/resellers/"+ridB, map[string]any{"status": "ACTIVE", "reason": "test restore"}, nil)
}

func TestIdempotency(t *testing.T) {
	e := setup(t)
	sup := e.signIn(t, "support@example.test")
	sup.reauth()
	acc := e.one(t, `SELECT id::text FROM customer_accounts WHERE email = 'customer05@example.test'`)
	body := map[string]any{"days": 7, "reason": "idempotency test"}
	if r := sup.req("POST", "/v1/admin/accounts/"+acc+"/grants", body, nil); r.Code != 428 {
		t.Fatalf("missing key: %d", r.Code)
	}
	k := map[string]string{"Idempotency-Key": "idem-test-0001"}
	r1 := sup.req("POST", "/v1/admin/accounts/"+acc+"/grants", body, k)
	r2 := sup.req("POST", "/v1/admin/accounts/"+acc+"/grants", body, k)
	if r1.Code != 201 || r2.Code != 201 || !bytes.Equal(r1.Body, r2.Body) || r2.Hdr.Get("Idempotent-Replayed") != "true" {
		t.Fatalf("replay: %d %d %s", r1.Code, r2.Code, r2.Hdr)
	}
	if n := e.one(t, `SELECT count(*)::text FROM entitlement_grants WHERE account_id = $1 AND reason = 'idempotency test'`, acc); n != "1" {
		t.Fatalf("granted %s times", n)
	}
	if r := sup.req("POST", "/v1/admin/accounts/"+acc+"/grants", map[string]any{"days": 8, "reason": "idempotency test"}, k); r.errCode() != "idempotency_key_reused" {
		t.Fatalf("reuse with another body: %s", r.Body)
	}
	// support_license_limited is limited to 31 days; no unlimited grant.
	if r := sup.req("POST", "/v1/admin/accounts/"+acc+"/grants", map[string]any{"days": 90, "reason": "too long"}, ikey()); r.Code != 422 {
		t.Fatalf("support 90 days: %d", r.Code)
	}
	if r := sup.req("POST", "/v1/admin/accounts/"+acc+"/grants", map[string]any{"reason": "forever"}, ikey()); r.Code != 422 {
		t.Fatalf("support unlimited: %d", r.Code)
	}
}

func TestLedgerSaleRefundPayout(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	fin := e.signIn(t, "finance@example.test")
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	// Fresh reseller with its own rate; an account attributed by its code.
	var cr struct {
		Reseller struct {
			ID           string `json:"id"`
			ReferralCode string `json:"referral_code"`
		} `json:"reseller"`
	}
	r := sa.req("POST", "/v1/admin/resellers", map[string]any{"legal_name": "Ledger Test Shop", "display_name": "Ledger Shop",
		"commission_rate_bps": 2000, "owner": map[string]string{"email": "ledger.owner@example.test", "display_name": "Owner"},
		"reason": "ledger test"}, nil)
	if r.Code != 201 {
		t.Fatalf("reseller: %d %s", r.Code, r.Body)
	}
	r.decode(t, &cr)
	rid := cr.Reseller.ID
	sup := e.signIn(t, "support@example.test")
	var acct struct {
		ID string `json:"id"`
	}
	r = sup.req("POST", "/v1/admin/accounts", map[string]any{"email": "ledger.customer@example.test",
		"referral_code": strings.ToLower(cr.Reseller.ReferralCode), "reason": "ledger test"}, nil)
	if r.Code != 201 {
		t.Fatalf("account: %d %s", r.Code, r.Body)
	}
	r.decode(t, &acct)
	product := e.one(t, `SELECT id::text FROM products WHERE sku = 'sub.year'`)
	fin.reauth()
	sale := func(ref string, amount int64, envName string) string {
		var p struct {
			PurchaseID string  `json:"purchase_id"`
			Entry      *string `json:"commission_entry_id"`
		}
		r := fin.req("POST", "/v1/admin/accounts/"+acct.ID+"/purchases", map[string]any{"product_id": product,
			"environment": envName, "external_ref": ref, "amount_minor": amount, "currency": "IRR",
			"occurred_at": e.clk.now().UTC().Format(time.RFC3339), "reason": "ledger test sale"}, ikey())
		if r.Code != 201 {
			t.Fatalf("sale: %d %s", r.Code, r.Body)
		}
		r.decode(t, &p)
		if p.Entry == nil {
			t.Fatal("no commission entry for an attributed sale")
		}
		return p.PurchaseID
	}
	p1 := sale("LEDGER-1", 1_000_000, "production")
	p2 := sale("LEDGER-2", 2_000_000, "production")
	sale("LEDGER-3", 500_000, "sandbox")
	if r := fin.req("POST", "/v1/admin/accounts/"+acct.ID+"/purchases", map[string]any{"product_id": product,
		"environment": "production", "external_ref": "LEDGER-1", "amount_minor": 1, "currency": "IRR",
		"occurred_at": e.clk.now().UTC().Format(time.RFC3339), "reason": "duplicate"}, ikey()); r.Code != 409 {
		t.Fatalf("duplicate external ref: %d", r.Code)
	}
	// An inactive product cannot be sold.
	if _, err := e.pool.Exec(ctx, `INSERT INTO products (sku, name_fa, name_en, kind, duration_days, active)
		VALUES ('retired.pass', 'قدیمی', 'Retired', 'term_pass', 30, false)`); err != nil {
		t.Fatal(err)
	}
	if r := fin.req("POST", "/v1/admin/accounts/"+acct.ID+"/purchases", map[string]any{
		"product_id": e.one(t, `SELECT id::text FROM products WHERE sku = 'retired.pass'`), "environment": "production",
		"external_ref": "LEDGER-RETIRED", "amount_minor": 1, "currency": "IRR",
		"occurred_at": e.clk.now().UTC().Format(time.RFC3339), "reason": "inactive product"}, ikey()); r.Code != 422 {
		t.Fatalf("inactive product sold: %d %s", r.Code, r.Body)
	}
	amt := e.one(t, `SELECT amount_minor::text FROM commission_entries WHERE purchase_id = $1`, p1)
	if amt != "200000" {
		t.Fatalf("20%% of 1 000 000 = %s", amt)
	}
	// Paid history is immutable at the database level.
	if _, err := e.pool.Exec(ctx, `UPDATE commission_entries SET amount_minor = 1 WHERE purchase_id = $1`, p1); err == nil {
		t.Fatal("commission amount changed")
	}
	if _, err := e.pool.Exec(ctx, `UPDATE purchases SET amount_minor = 1 WHERE id = $1`, p1); err == nil {
		t.Fatal("purchase changed")
	}
	// Full refund of p1 before approval reverses its entry and ends the entitlement.
	r = fin.req("POST", "/v1/admin/purchases/"+p1+"/refunds", map[string]any{"amount_minor": 1_000_000, "external_ref": "LR-1",
		"occurred_at": e.clk.now().UTC().Format(time.RFC3339), "reason": "ledger test refund"}, ikey())
	if r.Code != 201 {
		t.Fatalf("refund: %d %s", r.Code, r.Body)
	}
	if st := e.one(t, `SELECT state FROM commission_entries WHERE purchase_id = $1 AND kind = 'sale'`, p1); st != "REVERSED" {
		t.Fatalf("state after full refund %s", st)
	}
	if n := e.one(t, `SELECT count(*)::text FROM entitlement_revocations v JOIN entitlement_grants g ON g.id = v.grant_id
		WHERE g.purchase_id = $1`, p1); n != "1" {
		t.Fatal("entitlement not ended by the full refund")
	}
	if r := fin.req("POST", "/v1/admin/purchases/"+p1+"/refunds", map[string]any{"amount_minor": 1, "external_ref": "LR-1b",
		"occurred_at": e.clk.now().UTC().Format(time.RFC3339), "reason": "over refund"}, ikey()); r.Code != 422 {
		t.Fatalf("over-refund: %d", r.Code)
	}
	// Hold period: entries become ELIGIBLE only after commission_hold_days (14).
	if n, _ := e.srv.PromoteEligible(ctx); n != 0 {
		t.Fatalf("promoted %d entries before the hold ended", n)
	}
	e.clk.add(15 * 24 * time.Hour)
	if _, err := e.srv.PromoteEligible(ctx); err != nil {
		t.Fatal(err)
	}
	fin = e.signIn(t, "finance@example.test")
	fin.reauth()
	ids := []string{e.one(t, `SELECT id::text FROM commission_entries WHERE purchase_id = $1 AND kind = 'sale'`, p2),
		e.one(t, `SELECT id::text FROM commission_entries WHERE reseller_id = $1 AND environment = 'sandbox'`, rid)}
	if r := fin.req("POST", "/v1/admin/commissions/approve", map[string]any{"entry_ids": ids, "reason": "ledger test"}, ikey()); r.Code != 200 {
		t.Fatalf("approve: %d %s", r.Code, r.Body)
	}
	// Partial refund of p2 after approval: a negative, append-only adjustment.
	r = fin.req("POST", "/v1/admin/purchases/"+p2+"/refunds", map[string]any{"amount_minor": 500_000, "external_ref": "LR-2",
		"occurred_at": e.clk.now().UTC().Format(time.RFC3339), "reason": "partial"}, ikey())
	if r.Code != 201 {
		t.Fatalf("partial refund: %d %s", r.Code, r.Body)
	}
	if adj := e.one(t, `SELECT amount_minor::text FROM commission_entries WHERE kind = 'refund_adjustment' AND purchase_id = $1`, p2); adj != "-100000" {
		t.Fatalf("adjustment %s", adj)
	}
	// The owner sets a password through the invite path (direct here) and requests a payout.
	hash := e.one(t, `SELECT password_hash FROM staff_users WHERE email = 'finance@example.test'`)
	e.pool.Exec(ctx, `UPDATE staff_users SET status = 'ACTIVE', password_hash = $1 WHERE email = 'ledger.owner@example.test'`, hash) //nolint:errcheck
	e.logins["ledger.owner@example.test"] = seed.Login{Email: "ledger.owner@example.test", Password: seed.Password}
	ow := &client{t: t, e: e, login: e.logins["ledger.owner@example.test"]}
	r = ow.req("POST", "/v1/auth/login", map[string]string{"email": "ledger.owner@example.test", "password": seed.Password}, nil)
	var sv map[string]any
	r.decode(t, &sv)
	ow.csrf = sv["csrf_token"].(string)
	ow.req("POST", "/v1/auth/mfa/setup", nil, nil).decode(t, &sv)
	ow.login.TOTPSecret = sv["secret"].(string)
	ow.req("POST", "/v1/auth/mfa/activate", map[string]string{"code": ow.code()}, nil).decode(t, &sv)
	ow.csrf = sv["session"].(map[string]any)["csrf_token"].(string)
	r = ow.req("POST", "/v1/portal/payouts", map[string]any{"currency": "IRR"}, ikey())
	if r.Code != 201 {
		t.Fatalf("payout request: %d %s", r.Code, r.Body)
	}
	var po struct {
		ID          string `json:"id"`
		AmountMinor int64  `json:"amount_minor"`
	}
	r.decode(t, &po)
	if po.AmountMinor != 300_000 { // 400 000 sale commission - 100 000 adjustment; the sandbox entry is excluded
		t.Fatalf("payout amount %d", po.AmountMinor)
	}
	if r := ow.req("POST", "/v1/portal/payouts", map[string]any{"currency": "IRR"}, ikey()); r.Code != 409 {
		t.Fatalf("second open payout: %d", r.Code)
	}
	if r := fin.req("POST", "/v1/admin/payouts/"+po.ID+"/mark-paid", map[string]any{"reason": "too early", "paid_reference": "T-1"}, ikey()); r.Code != 409 {
		t.Fatalf("paid before approval: %d", r.Code)
	}
	fin.req("POST", "/v1/admin/payouts/"+po.ID+"/approve", map[string]any{"reason": "ledger test"}, ikey())
	if r := fin.req("POST", "/v1/admin/payouts/"+po.ID+"/mark-paid", map[string]any{"reason": "ledger test", "paid_reference": "TRANSFER-1"}, ikey()); r.Code != 200 {
		t.Fatalf("mark paid: %d %s", r.Code, r.Body)
	}
	if st := e.one(t, `SELECT string_agg(DISTINCT state, ',') FROM commission_entries WHERE payout_id = $1`, po.ID); st != "PAID" {
		t.Fatalf("entries after payment %s", st)
	}
	if st := e.one(t, `SELECT state FROM commission_entries WHERE reseller_id = $1 AND environment = 'sandbox'`, rid); st != "APPROVED" {
		t.Fatalf("sandbox entry was paid: %s", st)
	}
	// Every state change is an event.
	if n := e.one(t, `SELECT count(*)::text FROM commission_events ev JOIN commission_entries en ON en.id = ev.entry_id
		WHERE en.reseller_id = $1`, rid); n < "8" && len(n) == 1 {
		t.Fatalf("events %s", n)
	}
}

func TestManualGrantCannotRevokePurchase(t *testing.T) {
	e := setup(t)
	sup := e.signIn(t, "support@example.test")
	sup.reauth()
	g := e.one(t, `SELECT id::text FROM entitlement_grants WHERE source = 'purchase' LIMIT 1`)
	if r := sup.req("POST", "/v1/admin/grants/"+g+"/revoke", map[string]any{"reason": "try"}, ikey()); r.Code != 409 {
		t.Fatalf("purchase grant revoked by support: %d %s", r.Code, r.Body)
	}
}

func TestDiagnosticsAllowlistOverHTTP(t *testing.T) {
	e := setup(t)
	sup := e.signIn(t, "support@example.test")
	cs := e.one(t, `SELECT id::text FROM support_cases LIMIT 1`)
	if r := sup.req("POST", "/v1/admin/support/cases/"+cs+"/diagnostics", map[string]any{"data": map[string]any{
		"sms_body": "hello"}, "reason": "test"}, nil); r.Code != 422 {
		t.Fatalf("sms body accepted: %d", r.Code)
	}
}

func TestReleasePairIsSeatOnly(t *testing.T) {
	e := setup(t)
	sup := e.signIn(t, "support@example.test")
	sup.reauth()
	id := e.one(t, `SELECT id::text FROM device_pairs WHERE released_at IS NULL LIMIT 1`)
	if r := sup.req("POST", "/v1/admin/device-pairs/"+id+"/release", map[string]any{"reason": "phone replaced"}, nil); r.Code != 200 {
		t.Fatalf("release: %d %s", r.Code, r.Body)
	}
	// The table has no column that could hold key, pairing or link material.
	cols := e.one(t, `SELECT string_agg(column_name, ',' ORDER BY column_name) FROM information_schema.columns
		WHERE table_name = 'device_pairs'`)
	for _, bad := range []string{"key", "psk", "qr", "fingerprint", "hash", "token", "phone", "msisdn", "imei", "serial",
		"bluetooth", "ble", "mac", "addr", "uuid", "peer", "link", "advert", "number"} {
		if strings.Contains(cols, bad) {
			t.Fatalf("device_pairs has a %q column: %s", bad, cols)
		}
	}
}

func TestAuditChainDetectsTampering(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	var v struct {
		OK      bool  `json:"ok"`
		Checked int64 `json:"checked"`
	}
	sa.req("GET", "/v1/admin/audit/verify", nil, nil).decode(t, &v)
	if !v.OK || v.Checked < 10 {
		t.Fatalf("chain %+v", v)
	}
	// Simulate a direct database edit by someone who can disable the trigger (a database superuser).
	ctx := context.Background()
	id := e.one(t, `SELECT min(id)::text FROM audit_events WHERE action = 'staff.create'`)
	orig := e.one(t, `SELECT reason FROM audit_events WHERE id = $1`, id)
	mustExec := func(sql string, args ...any) {
		if _, err := e.pool.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	mustExec(`ALTER TABLE audit_events DISABLE TRIGGER audit_events_append_only`)
	mustExec(`UPDATE audit_events SET reason = 'edited' WHERE id = $1`, id)
	var broken struct {
		OK       bool   `json:"ok"`
		BrokenAt *int64 `json:"broken_at"`
	}
	sa.req("GET", "/v1/admin/audit/verify", nil, nil).decode(t, &broken)
	mustExec(`UPDATE audit_events SET reason = $2 WHERE id = $1`, id, orig)
	mustExec(`ALTER TABLE audit_events ENABLE TRIGGER audit_events_append_only`)
	if broken.OK || broken.BrokenAt == nil || fmt.Sprint(*broken.BrokenAt) != id {
		t.Fatalf("tampering not detected: %+v", broken)
	}
	sa.req("GET", "/v1/admin/audit/verify", nil, nil).decode(t, &v)
	if !v.OK {
		t.Fatal("chain not restored")
	}
	_ = base64.StdEncoding
}
