// Package seed fills an empty development or test database with synthetic data only: example.test emails, made-up
// shop names, no phone numbers, no message or call content. It drives the real HTTP handlers in-process, so every
// seeded mutation passes the same validation, authorization and audit as a person's would.
package seed

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pc30cc/simist/services/api/internal/config"
	"github.com/pc30cc/simist/services/api/internal/security"
	"github.com/pc30cc/simist/services/api/internal/server"
)

// Password is the synthetic password of every seeded login (development and tests only).
const Password = "synthetic-Password-0001"

type Login struct {
	Email      string `json:"email"`
	Role       string `json:"role"`
	Password   string `json:"password"`
	TOTPSecret string `json:"totp_secret,omitempty"`
	Reseller   string `json:"reseller,omitempty"`
}

type clock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *clock) now() time.Time { c.mu.Lock(); defer c.mu.Unlock(); return c.t }
func (c *clock) step()          { c.mu.Lock(); c.t = c.t.Add(31 * time.Second); c.mu.Unlock() }

// Run seeds once; a database that already has users is left unchanged.
func Run(ctx context.Context, cfg config.Config, pool *pgxpool.Pool, log *slog.Logger, out string) error {
	var n int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM staff_users`).Scan(&n); err != nil {
		return err
	}
	if n > 0 {
		return errors.New("the database already has users; seed-synthetic only fills an empty database")
	}
	// The seed's clock starts two hours back and advances 31 s per code, so every seeded fact lies in the past.
	clk := &clock{t: time.Now().Add(-2 * time.Hour)}
	quiet := slog.New(slog.NewTextHandler(os_discard{}, nil))
	srv, err := server.New(cfg, pool, quiet, server.WithClock(clk.now))
	if err != nil {
		return err
	}
	box, err := security.NewBox(cfg.DataKey)
	if err != nil {
		return err
	}
	h := srv.Handler()
	hash, err := security.HashPassword(Password, security.DefaultArgon2)
	if err != nil {
		return err
	}
	logins := []Login{}
	addUser := func(email, name, role string, resellerID *string, mfa bool) (Login, error) {
		var id string
		if err := pool.QueryRow(ctx, `INSERT INTO staff_users (email, display_name, role, reseller_id, status, password_hash)
			VALUES ($1,$2,$3,$4,'ACTIVE',$5) RETURNING id`, email, name, role, resellerID, hash).Scan(&id); err != nil {
			return Login{}, err
		}
		l := Login{Email: email, Role: role, Password: Password}
		if mfa {
			secret, _, err := security.NewTOTPSecret("Synthetic", email)
			if err != nil {
				return l, err
			}
			sealed, err := box.Seal([]byte(secret), []byte("totp:"+id))
			if err != nil {
				return l, err
			}
			if _, err := pool.Exec(ctx, `UPDATE staff_users SET totp_secret_enc = $2, totp_enabled = true WHERE id = $1`, id, sealed); err != nil {
				return l, err
			}
			l.TOTPSecret = secret
		}
		logins = append(logins, l)
		return l, nil
	}
	admins := map[string]Login{}
	for _, u := range []struct{ email, name, role string }{
		{"superadmin@example.test", "مدیر ارشد نمونه", "super_admin"},
		{"finance@example.test", "مالی نمونه", "finance"},
		{"support@example.test", "پشتیبان نمونه", "support_license_limited"},
		{"viewer@example.test", "پشتیبان فقط‌خواندنی", "support_readonly"},
		{"release@example.test", "مدیر انتشار نمونه", "release_manager"},
	} {
		l, err := addUser(u.email, u.name, u.role, nil, true)
		if err != nil {
			return err
		}
		admins[u.role] = l
	}

	sa := &client{h: h, clk: clk, login: admins["super_admin"]}
	fin := &client{h: h, clk: clk, login: admins["finance"]}
	sup := &client{h: h, clk: clk, login: admins["support_license_limited"]}
	rel := &client{h: h, clk: clk, login: admins["release_manager"]}
	for _, c := range []*client{sa, fin, sup, rel} {
		if err := c.signIn(); err != nil {
			return fmt.Errorf("sign in %s: %w", c.login.Email, err)
		}
	}
	// Synthetic commission terms so the ledger has rows; clearly labelled, not an owner decision.
	if _, err := sa.do("PATCH", "/v1/admin/settings", map[string]any{"commission_rate_bps": 1000,
		"commission_base": "SYNTHETIC SEED VALUE - not an owner decision", "commission_hold_days": 0,
		"support_email": "support@example.test", "reason": "synthetic seed data"}, nil); err != nil {
		return err
	}
	type product struct{ ID string }
	products := map[string]string{}
	for _, p := range []map[string]any{
		{"sku": "pass.month", "name_fa": "اشتراک یک‌ماهه", "name_en": "One-month pass", "kind": "term_pass", "duration_days": 30},
		{"sku": "sub.year", "name_fa": "اشتراک سالانه", "name_en": "Yearly subscription", "kind": "subscription", "duration_days": 365},
		{"sku": "lifetime", "name_fa": "دائمی", "name_en": "Lifetime", "kind": "lifetime"},
	} {
		p["reason"] = "synthetic seed data"
		var r struct {
			ID string `json:"id"`
		}
		if _, err := fin.do("POST", "/v1/admin/products", p, &r); err != nil {
			return err
		}
		products[p["sku"].(string)] = r.ID
		if _, err := fin.do("PUT", "/v1/admin/products/"+r.ID+"/prices", map[string]any{"region": "IR", "currency": "IRR",
			"amount_minor": map[string]int64{"pass.month": 1_500_000, "sub.year": 12_000_000, "lifetime": 30_000_000}[p["sku"].(string)],
			"reason":       "synthetic draft price"}, nil); err != nil {
			return err
		}
	}
	shops := []struct{ legal, name, city, owner, staff string }{
		{"فروشگاه نمونه الف (داده ساختگی)", "موبایل نمونه الف", "شهر نمونه", "owner.alef@example.test", "staff.alef@example.test"},
		{"فروشگاه نمونه ب (داده ساختگی)", "موبایل نمونه ب", "شهر نمونه", "owner.be@example.test", "staff.be@example.test"},
		{"Sample Shop C (synthetic)", "Sample Mobile C", "Sample City", "owner.c@example.test", ""},
	}
	resellerIDs := []string{}
	for i, sh := range shops {
		var r struct {
			Reseller struct {
				ID           string `json:"id"`
				ReferralCode string `json:"referral_code"`
			} `json:"reseller"`
		}
		body := map[string]any{"legal_name": sh.legal, "display_name": sh.name, "city": sh.city,
			"contact_email": fmt.Sprintf("shop%d@example.test", i+1), "notes": "synthetic seed data",
			"owner": map[string]string{"email": sh.owner, "display_name": "مالک " + sh.name}, "reason": "synthetic seed data"}
		if i == 2 {
			body["commission_rate_bps"] = 1500
		}
		if _, err := sa.do("POST", "/v1/admin/resellers", body, &r); err != nil {
			return err
		}
		rid := r.Reseller.ID
		resellerIDs = append(resellerIDs, rid)
		if sh.staff != "" {
			if _, err := sa.do("POST", "/v1/admin/resellers/"+rid+"/staff", map[string]any{"email": sh.staff,
				"display_name": "فروشنده " + sh.name, "role": "reseller_staff", "reason": "synthetic seed data"}, nil); err != nil {
				return err
			}
		}
		// Give the invited shop users a password (and the owner a TOTP secret) directly, for local testing.
		for _, em := range []string{sh.owner, sh.staff} {
			if em == "" {
				continue
			}
			var uid, role string
			if err := pool.QueryRow(ctx, `UPDATE staff_users SET status = 'ACTIVE', password_hash = $2 WHERE email = $1
				RETURNING id, role`, em, hash).Scan(&uid, &role); err != nil {
				return err
			}
			l := Login{Email: em, Role: role, Password: Password, Reseller: sh.name}
			if role == "reseller_owner" {
				secret, _, _ := security.NewTOTPSecret("Synthetic", em)
				sealed, err := box.Seal([]byte(secret), []byte("totp:"+uid))
				if err != nil {
					return err
				}
				if _, err := pool.Exec(ctx, `UPDATE staff_users SET totp_secret_enc = $2, totp_enabled = true WHERE id = $1`, uid, sealed); err != nil {
					return err
				}
				l.TOTPSecret = secret
			}
			logins = append(logins, l)
		}
	}
	// Customers: some registered at shops (with consent), some created by support, some by referral code.
	owners := map[int]*client{}
	for i, sh := range shops {
		var l Login
		for _, x := range logins {
			if x.Email == sh.owner {
				l = x
			}
		}
		owners[i] = &client{h: h, clk: clk, login: l}
		if err := owners[i].signIn(); err != nil {
			return err
		}
	}
	accounts := []string{}
	for i := 1; i <= 24; i++ {
		email := fmt.Sprintf("customer%02d@example.test", i)
		shop := i % 4 // 0 = no reseller
		if shop > 0 && i%2 == 0 {
			if _, err := owners[shop-1].do("POST", "/v1/portal/customers", map[string]any{"email": email, "consent_shown": true}, nil); err != nil {
				return err
			}
		} else {
			body := map[string]any{"email": email, "reason": "synthetic seed data"}
			if shop > 0 {
				var code string
				if err := pool.QueryRow(ctx, `SELECT referral_code FROM resellers WHERE id = $1`, resellerIDs[shop-1]).Scan(&code); err != nil {
					return err
				}
				body["referral_code"] = code
			}
			if _, err := sup.do("POST", "/v1/admin/accounts", body, nil); err != nil {
				return err
			}
		}
		var id string
		if err := pool.QueryRow(ctx, `SELECT id FROM customer_accounts WHERE email = $1`, email).Scan(&id); err != nil {
			return err
		}
		accounts = append(accounts, id)
	}
	// Sales recorded by finance (manual records; no payment provider).
	purchaseIDs := []string{}
	for i, acc := range accounts {
		if i%3 == 2 {
			continue
		}
		sku := []string{"pass.month", "sub.year", "lifetime"}[i%3]
		amount := map[string]int64{"pass.month": 1_500_000, "sub.year": 12_000_000, "lifetime": 30_000_000}[sku]
		env := "production"
		if i%5 == 0 {
			env = "sandbox"
		}
		var r struct {
			PurchaseID string `json:"purchase_id"`
		}
		if _, err := fin.do("POST", "/v1/admin/accounts/"+acc+"/purchases", map[string]any{"product_id": products[sku],
			"environment": env, "external_ref": fmt.Sprintf("SYN-%04d", i+1), "amount_minor": amount, "currency": "IRR",
			"occurred_at": clk.now().UTC().Format(time.RFC3339), "reason": "synthetic seed sale"}, &r); err != nil {
			return err
		}
		purchaseIDs = append(purchaseIDs, r.PurchaseID)
	}
	// One full and one partial refund.
	if len(purchaseIDs) > 3 {
		for j, pid := range purchaseIDs[2:4] {
			var amt int64
			if err := pool.QueryRow(ctx, `SELECT amount_minor FROM purchases WHERE id = $1`, pid).Scan(&amt); err != nil {
				return err
			}
			if j == 1 {
				amt /= 2
			}
			if _, err := fin.do("POST", "/v1/admin/purchases/"+pid+"/refunds", map[string]any{"amount_minor": amt,
				"external_ref": fmt.Sprintf("SYN-REFUND-%d", j+1), "occurred_at": clk.now().UTC().Format(time.RFC3339),
				"reason": "synthetic seed refund"}, nil); err != nil {
				return err
			}
		}
	}
	// A support grant within the support limit.
	if _, err := sup.do("POST", "/v1/admin/accounts/"+accounts[2]+"/grants", map[string]any{"days": 14,
		"reason": "synthetic: compensation for a reported outage"}, nil); err != nil {
		return err
	}
	// Sanitized pair facts (no keys or identifiers; the apps have no account API yet, so these are inserted directly).
	compat := []string{"COMPATIBLE", "COMPATIBLE", "LIMITED", "UNKNOWN"}
	for i, acc := range accounts[:12] {
		if _, err := pool.Exec(ctx, `INSERT INTO device_pairs (account_id, gateway_os, gateway_app_version, companion_os,
			companion_app_version, compatibility) VALUES ($1,$2,$3,$4,$5,$6)`, acc, fmt.Sprintf("Android %d", 13+i%4),
			fmt.Sprintf("0.%d.0", 3+i%2), fmt.Sprintf("iOS %d", 17+i%3), fmt.Sprintf("0.%d.0", 3+i%2), compat[i%4]); err != nil {
			return err
		}
	}
	// Support cases with allowlisted diagnostics.
	for i, subj := range []string{"اتصال بعد از قفل صفحه قطع می‌شود (نمونه)", "Billing question (synthetic)", "مجوز پیامک داده نشده (نمونه)"} {
		var r struct {
			ID string `json:"id"`
		}
		if _, err := sup.do("POST", "/v1/admin/support/cases", map[string]any{"account_id": accounts[i], "subject": subj,
			"category": []string{"transport", "billing", "permission"}[i], "note": "یادداشت نمونه؛ هیچ محتوای پیام یا تماسی ثبت نمی‌شود."}, &r); err != nil {
			return err
		}
		if i == 0 {
			if _, err := sup.do("POST", "/v1/admin/support/cases/"+r.ID+"/diagnostics", map[string]any{"data": map[string]any{
				"gateway_os": "Android 15", "companion_os": "iOS 18.2", "link_state": "DEGRADED", "reconnects_24h": 7,
				"background_refresh_enabled": false}, "reason": "reviewed synthetic diagnostics"}, nil); err != nil {
				return err
			}
		}
	}
	for _, r := range []map[string]any{
		{"kind": "app_android", "version": "0.4.0", "min_os": "Android 10", "notes_fa": "نسخهٔ آزمایشی نمونه", "notes_en": "Synthetic test build"},
		{"kind": "app_ios", "version": "0.4.0", "min_os": "iOS 17", "notes_fa": "نسخهٔ آزمایشی نمونه", "notes_en": "Synthetic test build"},
		{"kind": "compatibility", "version": "1.0.0", "notes_fa": "فهرست سازگاری نمونه", "notes_en": "Synthetic catalogue"},
	} {
		r["reason"] = "synthetic seed data"
		if _, err := rel.do("POST", "/v1/admin/releases", r, nil); err != nil {
			return err
		}
	}
	// Hold periods (0 days while seeding) end; finance approves; shop A requests a payout; finance approves and marks paid.
	if _, err := srv.PromoteEligible(ctx); err != nil {
		return err
	}
	var eligible []string
	rows, err := pool.Query(ctx, `SELECT id FROM commission_entries WHERE state = 'ELIGIBLE' AND reseller_id = ANY($1)`,
		[]string{resellerIDs[0], resellerIDs[2]})
	if err != nil {
		return err
	}
	for rows.Next() {
		var id string
		rows.Scan(&id) //nolint:errcheck
		eligible = append(eligible, id)
	}
	rows.Close()
	if len(eligible) > 0 {
		if _, err := fin.do("POST", "/v1/admin/commissions/approve", map[string]any{"entry_ids": eligible,
			"reason": "synthetic seed approval"}, nil); err != nil {
			return err
		}
		var p struct {
			ID string `json:"id"`
		}
		if _, err := owners[0].do("POST", "/v1/portal/payouts", map[string]any{"currency": "IRR"}, &p); err == nil && p.ID != "" {
			if _, err := fin.do("POST", "/v1/admin/payouts/"+p.ID+"/approve", map[string]any{"reason": "synthetic seed"}, nil); err != nil {
				return err
			}
			if _, err := fin.do("POST", "/v1/admin/payouts/"+p.ID+"/mark-paid", map[string]any{"reason": "synthetic seed",
				"paid_reference": "SYN-TRANSFER-1"}, nil); err != nil {
				return err
			}
		}
	}
	// Back to the default hold, keep the synthetic rate; let real-time codes work again after the fast clock.
	if _, err := sa.do("PATCH", "/v1/admin/settings", map[string]any{"commission_hold_days": 14, "reason": "synthetic seed done"}, nil); err != nil {
		return err
	}
	if _, err := pool.Exec(ctx, `UPDATE staff_users SET totp_last_step = 0`); err != nil {
		return err
	}
	if _, err := pool.Exec(ctx, `UPDATE staff_sessions SET revoked_at = now() WHERE revoked_at IS NULL`); err != nil {
		return err
	}
	if out != "" {
		b, _ := json.MarshalIndent(map[string]any{"note": "SYNTHETIC test logins for a local database only", "logins": logins}, "", "  ")
		if err := os.WriteFile(out, b, 0o600); err != nil {
			return err
		}
	}
	log.Info("synthetic seed done", "users", len(logins), "accounts", len(accounts), "purchases", len(purchaseIDs))
	return nil
}

// client drives the handler in-process, as a browser would (cookie, CSRF header, re-auth when asked).
type client struct {
	h      http.Handler
	clk    *clock
	login  Login
	cookie *http.Cookie
	csrf   string
	keyN   int
}

func (c *client) raw(method, path string, body any) (*httptest.ResponseRecorder, error) {
	var b []byte
	if body != nil {
		var err error
		if b, err = json.Marshal(body); err != nil {
			return nil, err
		}
	}
	req := httptest.NewRequest(method, path, bytes.NewReader(b))
	req.Header.Set("Content-Type", "application/json")
	if c.cookie != nil {
		req.AddCookie(c.cookie)
	}
	if c.csrf != "" {
		req.Header.Set("X-CSRF-Token", c.csrf)
	}
	if method != "GET" {
		c.keyN++
		req.Header.Set("Idempotency-Key", fmt.Sprintf("seed-%s-%06d", strings.Split(c.login.Email, "@")[0], c.keyN))
	}
	rec := httptest.NewRecorder()
	c.h.ServeHTTP(rec, req)
	for _, ck := range rec.Result().Cookies() {
		if ck.MaxAge >= 0 && ck.Value != "" {
			c.cookie = ck
		}
	}
	return rec, nil
}

func (c *client) signIn() error {
	rec, _ := c.raw("POST", "/v1/auth/login", map[string]string{"email": c.login.Email, "password": c.login.Password})
	if rec.Code != 200 {
		return fmt.Errorf("login %d %s", rec.Code, rec.Body.String())
	}
	var s struct {
		State     string `json:"state"`
		CSRFToken string `json:"csrf_token"`
	}
	json.Unmarshal(rec.Body.Bytes(), &s) //nolint:errcheck
	c.csrf = s.CSRFToken
	if s.State == "MFA_PENDING" {
		c.clk.step()
		rec, _ = c.raw("POST", "/v1/auth/mfa/verify", map[string]string{"code": security.TOTPCodeAt(c.login.TOTPSecret, c.clk.now())})
		if rec.Code != 200 {
			return fmt.Errorf("mfa %d %s", rec.Code, rec.Body.String())
		}
		json.Unmarshal(rec.Body.Bytes(), &s) //nolint:errcheck
		c.csrf = s.CSRFToken
	}
	return nil
}

func (c *client) do(method, path string, body, out any) (int, error) {
	for attempt := 0; attempt < 2; attempt++ {
		rec, err := c.raw(method, path, body)
		if err != nil {
			return 0, err
		}
		if rec.Code == 403 && strings.Contains(rec.Body.String(), "reauth_required") && attempt == 0 {
			c.clk.step()
			r2, _ := c.raw("POST", "/v1/auth/reauth", map[string]string{"password": c.login.Password,
				"code": codeOrEmpty(c.login.TOTPSecret, c.clk.now())})
			if r2.Code != 200 {
				return r2.Code, fmt.Errorf("reauth %s: %d %s", c.login.Email, r2.Code, r2.Body.String())
			}
			continue
		}
		if rec.Code >= 300 {
			return rec.Code, fmt.Errorf("%s %s as %s: %d %s", method, path, c.login.Role, rec.Code, rec.Body.String())
		}
		if out != nil {
			if err := json.Unmarshal(rec.Body.Bytes(), out); err != nil {
				return rec.Code, err
			}
		}
		return rec.Code, nil
	}
	return 0, errors.New("unreachable")
}

func codeOrEmpty(secret string, t time.Time) string {
	if secret == "" {
		return ""
	}
	return security.TOTPCodeAt(secret, t)
}

type os_discard struct{}

func (os_discard) Write(p []byte) (int, error) { return len(p), nil }
