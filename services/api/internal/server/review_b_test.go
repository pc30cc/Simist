package server_test

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/pc30cc/simist/services/api/internal/security"
	"github.com/pc30cc/simist/services/api/internal/server"
)

// Review B1: a session alone (cookie + CSRF, re-auth window expired) must not reach a Reauth route by enrolling TOTP,
// and a password change needs the current password.
func TestStolenSessionCannotRefreshReauth(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	v := e.invite(t, sa, "b1.victim@example.test", "finance")
	if st := v.loginState(); st != "ACTIVE" {
		t.Fatalf("state %s", st)
	}
	e.clk.add(11 * time.Minute) // past the 10-minute re-auth window; the session itself is still valid
	if r := v.req("POST", "/v1/auth/mfa/setup", nil, nil); r.errCode() != "reauth_required" {
		t.Fatalf("setup without re-auth: %d %s", r.Code, r.Body)
	}
	if r := v.req("POST", "/v1/auth/mfa/activate", map[string]string{"code": "000000"}, nil); r.errCode() != "reauth_required" {
		t.Fatalf("activate without re-auth: %d %s", r.Code, r.Body)
	}
	if r := v.req("POST", "/v1/auth/password", map[string]string{"new_password": "another long passphrase 9"}, nil); r.errCode() != "reauth_required" {
		t.Fatalf("password change without re-auth: %d %s", r.Code, r.Body)
	}
	// After a real re-auth: enrolment works but does not move the re-auth time forward.
	v.reauth()
	reauthAt := e.one(t, `SELECT max(reauth_at)::text FROM staff_sessions s JOIN staff_users u ON u.id = s.user_id
		WHERE u.email = 'b1.victim@example.test' AND s.revoked_at IS NULL`)
	var su struct {
		Secret string `json:"secret"`
	}
	v.req("POST", "/v1/auth/mfa/setup", nil, nil).decode(t, &su)
	e.clk.add(31 * time.Second)
	r := v.req("POST", "/v1/auth/mfa/activate", map[string]string{"code": security.TOTPCodeAt(su.Secret, e.clk.now()),
		"current_password": "a long synthetic passphrase"}, nil)
	if r.Code != 200 {
		t.Fatalf("activate: %d %s", r.Code, r.Body)
	}
	var av struct {
		Session struct {
			CSRF string `json:"csrf_token"`
		} `json:"session"`
	}
	r.decode(t, &av)
	v.csrf = av.Session.CSRF
	if got := e.one(t, `SELECT max(reauth_at)::text FROM staff_sessions s JOIN staff_users u ON u.id = s.user_id
		WHERE u.email = 'b1.victim@example.test' AND s.revoked_at IS NULL`); got != reauthAt {
		t.Fatalf("enrolment moved the re-auth time: %s → %s", reauthAt, got)
	}
	// Inside the window, the password change still needs the current password.
	if r := v.req("POST", "/v1/auth/password", map[string]string{"new_password": "another long passphrase 9"}, nil); r.errCode() != "invalid_credentials" {
		t.Fatalf("password change without the current password: %d %s", r.Code, r.Body)
	}
	if r := v.req("POST", "/v1/auth/password", map[string]string{"current_password": "a long synthetic passphrase",
		"new_password": "another long passphrase 9"}, nil); r.Code != 204 {
		t.Fatalf("password change: %d %s", r.Code, r.Body)
	}
}

// Review B2: wrong second-factor codes lock the account even when the password is given again in between.
func TestMFAFailuresLockDespitePasswordAgain(t *testing.T) {
	e := setup(t)
	l := e.logins["release@example.test"]
	t.Cleanup(func() {
		e.pool.Exec(context.Background(), `UPDATE staff_users SET failed_logins = 0, locked_until = NULL WHERE email = $1`, l.Email) //nolint:errcheck
	})
	c := &client{t: t, e: e, login: l}
	for round := 0; round < 3; round++ {
		e.clk.add(2 * time.Minute) // refill the rate limits; the lock is what must stop the guessing
		if st := c.loginState(); st != "MFA_PENDING" {
			break
		}
		for i := 0; i < 2; i++ {
			c.req("POST", "/v1/auth/mfa/verify", map[string]string{"code": "000000"}, nil)
		}
	}
	// 6 wrong codes across 3 password sign-ins: the account is locked.
	if got := e.one(t, `SELECT (locked_until IS NOT NULL)::text FROM staff_users WHERE email = $1`, l.Email); got != "true" {
		t.Fatalf("not locked after repeated wrong codes (failed_logins %s)",
			e.one(t, `SELECT failed_logins::text FROM staff_users WHERE email = $1`, l.Email))
	}
}

// Review B3: codes are looked up under the data key; rotating SESSION_SECRET keeps them working, and old rows hashed
// under the session secret are re-hashed at start-up.
func TestCodesSurviveSessionSecretRotation(t *testing.T) {
	e := setup(t)
	fin := e.signIn(t, "finance@example.test")
	ow := e.signIn(t, "owner.alef@example.test")
	var np struct {
		ID string `json:"id"`
	}
	fin.req("POST", "/v1/admin/packages", map[string]any{"name_fa": "۲ کد", "name_en": "2 codes B3",
		"product_id": e.one(t, `SELECT id::text FROM products WHERE sku = 'pass.month'`), "code_count": 2,
		"price_minor": 2000, "currency": "IRT", "reason": "B3 test"}, nil).decode(t, &np)
	var b struct {
		Codes []string `json:"codes"`
	}
	ow.req("POST", "/v1/portal/packages/"+np.ID+"/buy", map[string]any{}, ikey()).decode(t, &b)
	if len(b.Codes) != 2 {
		t.Fatal("no codes")
	}
	// Code 2 is turned into a version-1 row (as written before the fix), then re-hashed.
	box, _ := security.NewBox(e.cfg.DataKey)
	norm := strings.ReplaceAll(b.Codes[1], "-", "")
	old := security.MAC(e.cfg.SessionKey, "activation-code", norm)
	sealed, _ := box.Seal([]byte(b.Codes[1]), []byte("activation-code:"+old))
	if _, err := e.pool.Exec(context.Background(), `UPDATE activation_codes SET code_hash = $2, code_sealed = $3, lookup_v = 1
		WHERE code_last4 = $1`, norm[len(norm)-4:], old, sealed); err != nil {
		t.Fatal(err)
	}
	if n, err := e.srv.RehashCodes(context.Background()); err != nil || n != 1 {
		t.Fatalf("rehash: %d %v", n, err)
	}
	// A server with a new SESSION_SECRET (same data key) accepts both codes.
	cfg := e.cfg
	cfg.SessionKey = []byte("a-rotated-session-secret-32bytes")
	srv2, err := server.New(cfg, e.pool, slog.New(slog.NewTextHandler(io.Discard, nil)), server.WithClock(e.clk.now))
	if err != nil {
		t.Fatal(err)
	}
	e.signupVerified(t, "b3.rotation@example.test")
	cust := e.webLogin(t, "b3.rotation@example.test")
	call := func(method, path string, body string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		r.Header.Set("Content-Type", "application/json")
		r.AddCookie(cust.cookie)
		if cust.csrf != "" {
			r.Header.Set("X-CSRF-Token", cust.csrf)
		}
		w := httptest.NewRecorder()
		srv2.Handler().ServeHTTP(w, r)
		return w
	}
	// The CSRF token is derived from the session secret: read the new one.
	var sv struct {
		CSRF string `json:"csrf_token"`
	}
	w := call(http.MethodGet, "/v1/customer/session", "")
	if err := json.Unmarshal(w.Body.Bytes(), &sv); err != nil || sv.CSRF == "" {
		t.Fatalf("session on the rotated server: %d %s", w.Code, w.Body)
	}
	cust.csrf = sv.CSRF
	for _, code := range b.Codes {
		if w := call(http.MethodPost, "/v1/customer/redeem", `{"code":"`+code+`"}`); w.Code != 200 {
			t.Fatalf("code after rotation: %d %s", w.Code, w.Body)
		}
	}
}
