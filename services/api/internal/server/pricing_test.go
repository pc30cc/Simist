package server_test

import (
	"testing"
	"time"
)

func TestPricingDraftApproveHistoryTrialPublic(t *testing.T) {
	e := setup(t)
	fin := e.signIn(t, "finance@example.test")
	fin.reauth()
	pid := e.one(t, `SELECT id::text FROM products WHERE sku = 'pass.month'`)
	if r := fin.req("PUT", "/v1/admin/products/"+pid+"/prices", map[string]any{"region": "DE", "currency": "USD",
		"amount_minor": 499, "reason": "draft for a test region"}, nil); r.Code != 200 {
		t.Fatalf("draft price: %d %s", r.Code, r.Body)
	}
	// Finance cannot approve (owner decision = super_admin).
	if r := fin.req("POST", "/v1/admin/products/"+pid+"/prices/approve", map[string]any{"region": "DE", "currency": "USD",
		"reason": "try"}, nil); r.errCode() != "forbidden" {
		t.Fatalf("finance approved: %d %s", r.Code, r.Body)
	}
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	if r := sa.req("POST", "/v1/admin/products/"+pid+"/prices/approve", map[string]any{"region": "DE", "currency": "USD",
		"reason": "owner approved"}, nil); r.Code != 200 {
		t.Fatalf("approve: %d %s", r.Code, r.Body)
	}
	if st := e.one(t, `SELECT status FROM product_prices WHERE product_id = $1 AND region = 'DE'`, pid); st != "APPROVED" {
		t.Fatalf("status %s", st)
	}
	// A changed amount goes back to DRAFT; history keeps every step and is append-only.
	fin.req("PUT", "/v1/admin/products/"+pid+"/prices", map[string]any{"region": "DE", "currency": "USD", "amount_minor": 599, "reason": "new amount"}, nil)
	if st := e.one(t, `SELECT status FROM product_prices WHERE product_id = $1 AND region = 'DE'`, pid); st != "DRAFT" {
		t.Fatalf("changed price kept approval: %s", st)
	}
	if n := e.one(t, `SELECT count(*)::text FROM price_history WHERE product_id = $1 AND region = 'DE'`, pid); n != "3" {
		t.Fatalf("history rows %s", n)
	}
	if _, err := e.pool.Exec(t.Context(), `DELETE FROM price_history`); err == nil {
		t.Fatal("price history deleted")
	}
	var h struct {
		Items []map[string]any `json:"items"`
	}
	fin.req("GET", "/v1/admin/products/"+pid+"/price-history", nil, nil).decode(t, &h)
	if len(h.Items) < 3 {
		t.Fatalf("history api %d", len(h.Items))
	}
	if r := fin.req("PUT", "/v1/admin/products/"+pid+"/trial", map[string]any{"days": 7, "active": true, "reason": "7-day trial"}, nil); r.Code != 200 {
		t.Fatalf("trial: %d %s", r.Code, r.Body)
	}
	var pub struct {
		Plans []struct {
			SKU       string `json:"sku"`
			TrialDays *int   `json:"trial_days"`
			Prices    []struct {
				Region string `json:"region"`
				Status string `json:"status"`
			} `json:"prices"`
		} `json:"plans"`
		Connected bool `json:"payment_provider_connected"`
	}
	(&client{t: t, e: e}).req("GET", "/v1/public/pricing", nil, nil).decode(t, &pub)
	found := false
	for _, p := range pub.Plans {
		if p.SKU == "pass.month" {
			found = p.TrialDays != nil && *p.TrialDays == 7 && len(p.Prices) >= 2
		}
	}
	if !found || pub.Connected {
		t.Fatalf("public pricing %+v", pub)
	}
}

func TestDiscountCodeAttributesAndLimits(t *testing.T) {
	e := setup(t)
	fin := e.signIn(t, "finance@example.test")
	fin.reauth()
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	if r := sa.req("PATCH", "/v1/admin/settings", map[string]any{"commission_rate_bps": 1000, "reason": "test terms"}, nil); r.Code != 200 {
		t.Fatalf("terms: %d %s", r.Code, r.Body)
	}
	rid := e.one(t, `SELECT id::text FROM resellers WHERE display_name = 'Sample Mobile C'`)
	r := fin.req("POST", "/v1/admin/discount-codes", map[string]any{"code": "shopc10", "kind": "percent", "percent_bps": 1000,
		"reseller_id": rid, "max_redemptions": 1, "reason": "shop C launch code"}, nil)
	if r.Code != 201 {
		t.Fatalf("create code: %d %s", r.Code, r.Body)
	}
	if r := fin.req("POST", "/v1/admin/discount-codes", map[string]any{"code": "SHOPC10", "kind": "percent", "percent_bps": 500,
		"reason": "duplicate"}, nil); r.Code != 409 {
		t.Fatalf("duplicate code: %d", r.Code)
	}
	if r := fin.req("POST", "/v1/admin/discount-codes", map[string]any{"code": "BADAMT", "kind": "amount", "percent_bps": 5,
		"reason": "invalid"}, nil); r.Code != 422 {
		t.Fatalf("invalid code accepted: %d", r.Code)
	}
	// customer04 has no reseller in the seed.
	acc := e.one(t, `SELECT id::text FROM customer_accounts WHERE email = 'customer04@example.test'`)
	product := e.one(t, `SELECT id::text FROM products WHERE sku = 'sub.year'`)
	sale := func(ref string) resp {
		return fin.req("POST", "/v1/admin/accounts/"+acc+"/purchases", map[string]any{"product_id": product,
			"environment": "production", "external_ref": ref, "amount_minor": 10_800_000, "currency": "IRT",
			"occurred_at": e.clk.now().UTC().Format(time.RFC3339), "reason": "sale with a code", "discount_code": "SHOPC10"}, ikey())
	}
	if r := sale("DISC-1"); r.Code != 201 {
		t.Fatalf("sale with code: %d %s", r.Code, r.Body)
	}
	if got := e.one(t, `SELECT reseller_id::text || ' ' || source FROM referral_attributions WHERE account_id = $1`, acc); got != rid+" discount_code" {
		t.Fatalf("attribution %q", got)
	}
	if n := e.one(t, `SELECT count(*)::text FROM commission_entries e JOIN purchases p ON p.id = e.purchase_id
		WHERE p.external_ref = 'DISC-1'`); n != "1" {
		t.Fatalf("commission entries %s", n)
	}
	if r := sale("DISC-2"); r.Code != 422 {
		t.Fatalf("code used beyond max_redemptions: %d %s", r.Code, r.Body)
	}
}
