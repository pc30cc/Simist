package server_test

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/pc30cc/simist/services/api/internal/security"
)

const pass = "a long synthetic passphrase"

// Review N1, probe 1: a locked account cannot re-authenticate, even with the right password, until the lock ends.
func TestLockoutHoldsOnReauth(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	v := e.invite(t, sa, "n1.reauth@example.test", "finance")
	if st := v.loginState(); st != "ACTIVE" {
		t.Fatalf("state %s", st)
	}
	for i := 0; i < 5; i++ {
		if r := v.req("POST", "/v1/auth/reauth", map[string]string{"password": "wrong password guess"}, nil); r.Code != 401 {
			t.Fatalf("wrong re-auth %d: %d %s", i, r.Code, r.Body)
		}
	}
	if e.one(t, `SELECT (locked_until IS NOT NULL)::text FROM staff_users WHERE email = 'n1.reauth@example.test'`) != "true" {
		t.Fatal("not locked after 5 failures")
	}
	e.clk.add(2 * time.Minute) // the per-user re-auth limit has refilled; the lock (15 min) has not ended
	if r := v.req("POST", "/v1/auth/reauth", map[string]string{"password": pass}, nil); r.errCode() != "invalid_credentials" {
		t.Fatalf("re-auth while locked: %d %s", r.Code, r.Body)
	}
	e.clk.add(15 * time.Minute)
	if r := v.req("POST", "/v1/auth/reauth", map[string]string{"password": pass}, nil); r.Code != 200 {
		t.Fatalf("re-auth after the lock: %d %s", r.Code, r.Body)
	}
}

// Review N1, probe 2: password-change guesses are rate limited, lock the account, and the lock stops the change
// even with the right current password.
func TestLockoutHoldsOnPasswordChange(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	v := e.invite(t, sa, "n1.password@example.test", "finance")
	if st := v.loginState(); st != "ACTIVE" {
		t.Fatalf("state %s", st)
	}
	v.reauth()
	wrong := func(i int) {
		t.Helper()
		if r := v.req("POST", "/v1/auth/password", map[string]string{"current_password": "wrong guess " + string(rune('a'+i)),
			"new_password": "the attacker's new passphrase"}, nil); r.errCode() != "invalid_credentials" {
			t.Fatalf("wrong current password %d: %d %s", i, r.Code, r.Body)
		}
	}
	// Rate limit: 4 wrong guesses and one request with the right password but a too-short new one use up the minute.
	for i := 0; i < 4; i++ {
		wrong(i)
	}
	if r := v.req("POST", "/v1/auth/password", map[string]string{"current_password": pass, "new_password": "short"}, nil); r.Code != 422 {
		t.Fatalf("short new password: %d %s", r.Code, r.Body)
	}
	if r := v.req("POST", "/v1/auth/password", map[string]string{"current_password": "wrong guess z",
		"new_password": "the attacker's new passphrase"}, nil); r.Code != 429 {
		t.Fatalf("sixth request in a minute: %d %s", r.Code, r.Body)
	}
	e.clk.add(2 * time.Minute)
	wrong(4) // the fifth wrong guess locks the account
	if e.one(t, `SELECT (locked_until IS NOT NULL)::text FROM staff_users WHERE email = 'n1.password@example.test'`) != "true" {
		t.Fatal("not locked after 5 failures")
	}
	e.clk.add(2 * time.Minute) // inside the 10-minute re-auth window, limit refilled, account locked
	r := v.req("POST", "/v1/auth/password", map[string]string{"current_password": pass,
		"new_password": "the attacker's new passphrase"}, nil)
	if r.Code == 204 || (r.errCode() != "invalid_credentials" && r.errCode() != "reauth_required") {
		t.Fatalf("password change while locked: %d %s", r.Code, r.Body)
	}
	// After the lock the owner signs in with the unchanged password.
	e.clk.add(15 * time.Minute)
	if st := v.loginState(); st != "ACTIVE" {
		t.Fatalf("sign-in with the original password after the lock: %s", st)
	}
}

// Review N2: enrolling TOTP from a signed-in session needs the current password, even inside the re-auth window.
func TestMFAActivateNeedsCurrentPassword(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	v := e.invite(t, sa, "n2.enrol@example.test", "finance")
	if st := v.loginState(); st != "ACTIVE" {
		t.Fatalf("state %s", st)
	}
	v.reauth()
	var su struct {
		Secret string `json:"secret"`
	}
	v.req("POST", "/v1/auth/mfa/setup", nil, nil).decode(t, &su)
	if r := v.req("POST", "/v1/auth/mfa/activate", map[string]string{"code": security.TOTPCodeAt(su.Secret, e.clk.now())},
		nil); r.errCode() != "invalid_credentials" {
		t.Fatalf("activate without the current password: %d %s", r.Code, r.Body)
	}
	if e.one(t, `SELECT totp_enabled::text FROM staff_users WHERE email = 'n2.enrol@example.test'`) != "false" {
		t.Fatal("TOTP enabled without the password")
	}
	e.clk.add(31 * time.Second)
	if r := v.req("POST", "/v1/auth/mfa/activate", map[string]string{"code": security.TOTPCodeAt(su.Secret, e.clk.now()),
		"current_password": pass}, nil); r.Code != 200 {
		t.Fatalf("activate with the password: %d %s", r.Code, r.Body)
	}
}

// Review N3: a code row written without lookup_v (an API from before 0009 still running) carries the old key's hash;
// it must be tagged version 1 so the next start re-hashes it, and then it can be redeemed.
func TestCodeFromOldBinaryIsRehashed(t *testing.T) {
	e := setup(t)
	fin := e.signIn(t, "finance@example.test")
	ow := e.signIn(t, "owner.alef@example.test")
	var np struct {
		ID string `json:"id"`
	}
	fin.req("POST", "/v1/admin/packages", map[string]any{"name_fa": "۱ کد", "name_en": "1 code N3",
		"product_id": e.one(t, `SELECT id::text FROM products WHERE sku = 'pass.month'`), "code_count": 1,
		"price_minor": 1000, "currency": "IRT", "reason": "N3 test"}, nil).decode(t, &np)
	var b struct {
		Codes []string `json:"codes"`
	}
	ow.req("POST", "/v1/portal/packages/"+np.ID+"/buy", map[string]any{}, ikey()).decode(t, &b)
	if len(b.Codes) != 1 {
		t.Fatal("no code")
	}
	if v := e.one(t, `SELECT lookup_v::text FROM activation_codes WHERE code_last4 = $1`,
		strings.ReplaceAll(b.Codes[0], "-", "")[len(strings.ReplaceAll(b.Codes[0], "-", ""))-4:]); v != "2" {
		t.Fatalf("new code lookup_v = %s", v)
	}
	// What an old binary writes: the old key's hash and no lookup_v (the column default).
	box, _ := security.NewBox(e.cfg.DataKey)
	norm := strings.ReplaceAll(b.Codes[0], "-", "")
	old := security.MAC(e.cfg.SessionKey, "activation-code", norm)
	sealed, _ := box.Seal([]byte(b.Codes[0]), []byte("activation-code:"+old))
	if _, err := e.pool.Exec(context.Background(), `UPDATE activation_codes SET code_hash = $2, code_sealed = $3,
		lookup_v = DEFAULT WHERE code_last4 = $1`, norm[len(norm)-4:], old, sealed); err != nil {
		t.Fatal(err)
	}
	if n, err := e.srv.RehashCodes(context.Background()); err != nil || n != 1 {
		t.Fatalf("rehash: %d %v", n, err)
	}
	e.signupVerified(t, "n3.redeem@example.test")
	cust := e.webLogin(t, "n3.redeem@example.test")
	if r := cust.req("POST", "/v1/customer/redeem", map[string]string{"code": b.Codes[0]}, nil); r.Code != 200 {
		t.Fatalf("redeem: %d %s", r.Code, r.Body)
	}
}

// Review N8: with every Argon2 slot taken, unknown and known emails get the same 503 busy, so the answer does not
// tell which accounts exist.
func TestBusyAnswerDoesNotRevealAccounts(t *testing.T) {
	e := setup(t)
	e.signupVerified(t, "n8.known@example.test")
	old := security.ArgonWait
	security.ArgonWait = 50 * time.Millisecond
	release := security.HoldAllArgonSlotsForTest()
	t.Cleanup(func() { release(); security.ArgonWait = old })
	anon := &client{t: t, e: e}
	for _, email := range []string{"nobody.here@example.test", "superadmin@example.test"} {
		if r := anon.req("POST", "/v1/auth/login", map[string]string{"email": email, "password": "some guess here"}, nil); r.Code != 503 {
			t.Fatalf("staff login %s while busy: %d %s", email, r.Code, r.Body)
		}
	}
	for _, email := range []string{"nobody.here@example.test", "n8.known@example.test"} {
		if r := anon.req("POST", "/v1/customer/login", map[string]string{"email": email, "password": "some guess here",
			"client": "web"}, nil); r.Code != 503 {
			t.Fatalf("customer login %s while busy: %d %s", email, r.Code, r.Body)
		}
	}
}
