package server_test

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"
)

// TestPrepaidResellerFlow: wallet top-up, credit limit, package purchase, code redemption on the website (with
// extension of the current period), single use, expiry, refund of unused codes, top-up approval.
func TestPrepaidResellerFlow(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	fin := e.signIn(t, "finance@example.test")
	fin.reauth()
	ow := e.signIn(t, "owner.c@example.test")
	rid := e.one(t, `SELECT reseller_id::text FROM staff_users WHERE email = 'owner.c@example.test'`)
	pkg := e.one(t, `SELECT id::text FROM reseller_packages WHERE name_en = '5 one-month passes'`) // 6 000 000 IRT

	buy := func() resp { return ow.req("POST", "/v1/portal/packages/"+pkg+"/buy", map[string]any{}, ikey()) }
	// No balance and no credit: refused.
	if r := buy(); r.errCode() != "insufficient_balance" {
		t.Fatalf("buy without balance: %d %s", r.Code, r.Body)
	}
	// Credit is set by a super_admin only.
	if r := fin.req("POST", "/v1/admin/resellers/"+rid+"/credit-limit", map[string]any{"currency": "IRT",
		"credit_limit_minor": 10_000_000, "reason": "test credit"}, nil); r.errCode() != "forbidden" {
		t.Fatalf("finance set credit: %d", r.Code)
	}
	if r := sa.req("POST", "/v1/admin/resellers/"+rid+"/credit-limit", map[string]any{"currency": "IRT",
		"credit_limit_minor": 10_000_000, "reason": "test credit"}, nil); r.Code != 200 {
		t.Fatalf("set credit: %d %s", r.Code, r.Body)
	}
	r := buy()
	if r.Code != 201 {
		t.Fatalf("buy on credit: %d %s", r.Code, r.Body)
	}
	var bought struct {
		Codes   []string `json:"codes"`
		Balance int64    `json:"balance_minor"`
	}
	r.decode(t, &bought)
	if len(bought.Codes) != 5 || bought.Balance != -6_000_000 {
		t.Fatalf("bought %+v", bought)
	}
	// A second package would pass the credit limit (-12 000 000 < -10 000 000).
	if r := buy(); r.errCode() != "insufficient_balance" {
		t.Fatalf("beyond credit: %d %s", r.Code, r.Body)
	}
	// The reseller is listed as a debtor.
	var deb struct {
		Items []struct {
			ResellerID string `json:"reseller_id"`
			Balance    int64  `json:"balance_minor"`
		} `json:"items"`
	}
	fin.req("GET", "/v1/admin/wallets/debtors", nil, nil).decode(t, &deb)
	found := false
	for _, d := range deb.Items {
		found = found || (d.ResellerID == rid && d.Balance == -6_000_000)
	}
	if !found {
		t.Fatalf("debtors %+v", deb)
	}
	// The plain code is stored only sealed and hashed.
	if n := e.one(t, `SELECT count(*)::text FROM activation_codes WHERE code_hash = $1 OR position(convert_to($2, 'UTF8') in code_sealed) > 0`,
		bought.Codes[0], bought.Codes[0]); n != "0" {
		t.Fatal("code stored in clear")
	}
	// The owner sees usable codes in full; an admin sees only the last four characters.
	var pc, ac struct {
		Items []map[string]any `json:"items"`
	}
	ow.req("GET", "/v1/portal/codes?status=available", nil, nil).decode(t, &pc)
	fin.req("GET", "/v1/admin/resellers/"+rid+"/codes", nil, nil).decode(t, &ac)
	full := map[string]bool{}
	for _, it := range pc.Items {
		if c, _ := it["code"].(string); c != "" {
			full[c] = true
		}
	}
	for _, c := range bought.Codes {
		if !full[c] {
			t.Fatalf("owner cannot see code %s", c)
		}
	}
	for _, it := range ac.Items {
		if _, ok := it["code"]; ok {
			t.Fatal("admin sees a full code")
		}
	}

	// A customer redeems a code typed loosely (lower case, spaces, Persian digits are accepted).
	e.signupVerified(t, "redeemer@example.test")
	// Website only: an app token is refused on redeem, wallet and buy.
	cs, lr := e.appLogin(t, "redeemer@example.test", custPW, "a7d3f9a2-0b4c-4e1d-9f2a-3c5b7d9e1f20")
	if lr.Code != 200 {
		t.Fatalf("login: %d %s", lr.Code, lr.Body)
	}
	app := &client{t: t, e: e}
	for _, rq := range []struct{ m, p string }{{"POST", "/v1/customer/redeem"}, {"GET", "/v1/customer/wallet"}, {"POST", "/v1/customer/wallet/buy"}} {
		if r := app.req(rq.m, rq.p, map[string]string{"code": bought.Codes[0]}, bearer(cs.access)); r.errCode() != "web_only" {
			t.Fatalf("app token on %s: %d %s", rq.p, r.Code, r.Body)
		}
	}
	cust := e.webLogin(t, "redeemer@example.test")
	var h map[string]string
	loose := strings.ToLower(strings.ReplaceAll(bought.Codes[0], "-", " "))
	r = cust.req("POST", "/v1/customer/redeem", map[string]string{"code": loose}, h)
	if r.Code != 200 {
		t.Fatalf("redeem: %d %s", r.Code, r.Body)
	}
	var red struct {
		Starts time.Time  `json:"starts_at"`
		Ends   *time.Time `json:"ends_at"`
	}
	r.decode(t, &red)
	if red.Ends == nil || red.Ends.Sub(red.Starts) != 30*24*time.Hour {
		t.Fatalf("redeemed period %+v", red)
	}
	if r := cust.req("POST", "/v1/customer/redeem", map[string]string{"code": bought.Codes[0]}, h); r.errCode() != "code_used" {
		t.Fatalf("second use: %d %s", r.Code, r.Body)
	}
	if r := cust.req("POST", "/v1/customer/redeem", map[string]string{"code": "AAAA-BBBB-CCCC"}, h); r.errCode() != "code_invalid" {
		t.Fatalf("unknown code: %d %s", r.Code, r.Body)
	}
	// A second code extends: the new period starts when the first one ends.
	r = cust.req("POST", "/v1/customer/redeem", map[string]string{"code": bought.Codes[1]}, h)
	var red2 struct {
		Starts time.Time `json:"starts_at"`
	}
	r.decode(t, &red2)
	if !red2.Starts.Equal(*red.Ends) {
		t.Fatalf("second period starts %v, first ends %v", red2.Starts, red.Ends)
	}
	// An expired code is refused.
	if _, err := e.pool.Exec(t.Context(), `UPDATE activation_codes SET expires_at = now() - interval '1 day'
		WHERE id IN (SELECT ac.id FROM activation_codes ac JOIN package_orders o ON o.id = ac.order_id
		WHERE ac.reseller_id = $1 AND ac.status = 'AVAILABLE' AND o.source = 'purchase' ORDER BY ac.id LIMIT 1)`, rid); err != nil {
		t.Fatal(err)
	}
	pc.Items = nil
	ow.req("GET", "/v1/portal/codes?status=EXPIRED", nil, nil).decode(t, &pc)
	if len(pc.Items) != 1 || pc.Items[0]["code"] != nil {
		t.Fatalf("expired list %+v", pc.Items)
	}

	// Refund the three unused codes (the expired one included): 3 × 1 200 000 back to the wallet.
	var ids []string
	ac.Items = nil
	fin.req("GET", "/v1/admin/resellers/"+rid+"/codes?limit=100", nil, nil).decode(t, &ac)
	for _, it := range ac.Items {
		if (it["status"] == "AVAILABLE" || it["status"] == "EXPIRED") && it["order_source"] == "purchase" {
			ids = append(ids, it["id"].(string))
		}
	}
	if len(ids) != 3 {
		t.Fatalf("unused codes %d", len(ids))
	}
	redeemed := e.one(t, `SELECT id::text FROM activation_codes WHERE reseller_id = $1 AND status = 'REDEEMED' LIMIT 1`, rid)
	if r := fin.req("POST", "/v1/admin/resellers/"+rid+"/codes/refund", map[string]any{"code_ids": append(ids, redeemed),
		"reason": "test refund"}, ikey()); r.Code != 409 {
		t.Fatalf("refund of a used code: %d %s", r.Code, r.Body)
	}
	if r := fin.req("POST", "/v1/admin/resellers/"+rid+"/codes/refund", map[string]any{"code_ids": ids, "reason": "test refund"}, ikey()); r.Code != 200 {
		t.Fatalf("refund: %d %s", r.Code, r.Body)
	}
	if b := e.one(t, `SELECT balance_minor::text FROM wallets WHERE reseller_id = $1 AND currency = 'IRT'`, rid); b != "-2400000" {
		t.Fatalf("balance after refund %s", b)
	}
	// A refunded code no longer works.
	if r := cust.req("POST", "/v1/customer/redeem", map[string]string{"code": bought.Codes[4]}, h); r.errCode() != "code_invalid" {
		t.Fatalf("refunded code: %d %s", r.Code, r.Body)
	}

	// The reseller reports a transfer; finance approves it; the debt is paid.
	r = ow.req("POST", "/v1/portal/topups", map[string]any{"amount_minor": 2_400_000, "reference": "TRACK-123", "note": "card"}, nil)
	if r.Code != 201 {
		t.Fatalf("topup request: %d %s", r.Code, r.Body)
	}
	var tp struct {
		ID string `json:"id"`
	}
	r.decode(t, &tp)
	if b := e.one(t, `SELECT balance_minor::text FROM wallets WHERE reseller_id = $1`, rid); b != "-2400000" {
		t.Fatal("a request changed the balance before approval")
	}
	if r := fin.req("POST", "/v1/admin/wallet-topups/"+tp.ID+"/approve", map[string]any{"reason": "transfer seen on the statement"}, ikey()); r.Code != 200 {
		t.Fatalf("approve: %d %s", r.Code, r.Body)
	}
	if r := fin.req("POST", "/v1/admin/wallet-topups/"+tp.ID+"/approve", map[string]any{"reason": "again"}, ikey()); r.Code != 409 {
		t.Fatalf("approve twice: %d", r.Code)
	}
	if b := e.one(t, `SELECT balance_minor::text FROM wallets WHERE reseller_id = $1`, rid); b != "0" {
		t.Fatalf("balance after top-up %s", b)
	}
	// Every change is in the append-only history, and the last balance_after equals the balance.
	if _, err := e.pool.Exec(t.Context(), `UPDATE wallet_entries SET amount_minor = 1`); err == nil {
		t.Fatal("wallet entries changed")
	}
	if got := e.one(t, `SELECT ((SELECT balance_after FROM wallet_entries e WHERE e.wallet_id = w.id ORDER BY id DESC LIMIT 1)
		= w.balance_minor AND (SELECT sum(amount_minor) FROM wallet_entries e WHERE e.wallet_id = w.id) = w.balance_minor
		)::text FROM wallets w WHERE w.reseller_id = $1`, rid); got != "true" {
		t.Fatal("wallet history does not add up")
	}
	// An inactive package cannot be bought.
	fin.req("PATCH", "/v1/admin/packages/"+pkg, map[string]any{"active": false, "reason": "test"}, nil)
	if r := buy(); r.Code != 404 {
		t.Fatalf("inactive package: %d", r.Code)
	}
}

// TestCustomerWalletAndGifts: admin credit, buying a plan with the wallet, gifts to one and to all, permissions.
func TestCustomerWalletAndGifts(t *testing.T) {
	e := setup(t)
	sa := e.signIn(t, "superadmin@example.test")
	sa.reauth()
	fin := e.signIn(t, "finance@example.test")
	fin.reauth()
	e.signupVerified(t, "walleter@example.test")
	cust := e.webLogin(t, "walleter@example.test")
	var h map[string]string
	acc := e.one(t, `SELECT id::text FROM customer_accounts WHERE email = 'walleter@example.test'`)
	month := e.one(t, `SELECT id::text FROM products WHERE sku = 'pass.month'`) // approved 1 500 000 IRT in the seed

	n := 0
	buy := func() resp {
		n++
		return cust.req("POST", "/v1/customer/wallet/buy", map[string]string{"product_id": month,
			"request_id": fmt.Sprintf("00000000-0000-4000-8000-%012d", n)}, h)
	}
	if r := buy(); r.errCode() != "insufficient_balance" {
		t.Fatalf("buy with empty wallet: %d %s", r.Code, r.Body)
	}
	// Customers never go below zero, even by an admin debit.
	if r := fin.req("POST", "/v1/admin/wallets/adjust", map[string]any{"account_id": acc, "amount_minor": -1, "currency": "IRT",
		"reason": "test debit"}, ikey()); r.errCode() != "insufficient_balance" {
		t.Fatalf("debit below zero: %d %s", r.Code, r.Body)
	}
	if r := fin.req("POST", "/v1/admin/wallets/adjust", map[string]any{"account_id": acc, "amount_minor": 2_000_000, "currency": "IRT",
		"reference": "CARD-9", "reason": "test credit"}, ikey()); r.Code != 200 {
		t.Fatalf("credit: %d %s", r.Code, r.Body)
	}
	var w struct {
		Wallet struct {
			Balance int64 `json:"balance_minor"`
		} `json:"wallet"`
		Plans []struct {
			SKU   string `json:"sku"`
			Price int64  `json:"price_minor"`
		} `json:"plans"`
		Entries struct {
			Items []map[string]any `json:"items"`
		} `json:"entries"`
	}
	cust.req("GET", "/v1/customer/wallet", nil, h).decode(t, &w)
	if w.Wallet.Balance != 2_000_000 || len(w.Plans) == 0 {
		t.Fatalf("wallet %+v", w)
	}
	for _, it := range w.Entries.Items {
		if it["created_by"] != "" {
			t.Fatal("staff name shown to a customer")
		}
	}
	r := buy()
	if r.Code != 201 {
		t.Fatalf("buy: %d %s", r.Code, r.Body)
	}
	if b := e.one(t, `SELECT balance_minor::text FROM wallets WHERE account_id = $1`, acc); b != "500000" {
		t.Fatalf("balance after buy %s", b)
	}
	// The same request again (double click, retry) is answered without a second debit.
	again := cust.req("POST", "/v1/customer/wallet/buy", map[string]string{"product_id": month,
		"request_id": fmt.Sprintf("00000000-0000-4000-8000-%012d", n)}, h)
	if again.Code != 200 || !strings.Contains(string(again.Body), "already_done") {
		t.Fatalf("repeat: %d %s", again.Code, again.Body)
	}
	if b := e.one(t, `SELECT balance_minor::text FROM wallets WHERE account_id = $1`, acc); b != "500000" {
		t.Fatalf("balance after a repeated request %s", b)
	}
	var me struct {
		Entitled bool `json:"entitled"`
	}
	cust.req("GET", "/v1/customer/me", nil, h).decode(t, &me)
	if !me.Entitled {
		t.Fatal("no licence after a wallet purchase")
	}
	if r := buy(); r.errCode() != "insufficient_balance" {
		t.Fatalf("second buy: %d", r.Code)
	}

	// Gifts: super_admin only.
	gift := func(c *client, body map[string]any) resp { return c.req("POST", "/v1/admin/gifts", body, ikey()) }
	if r := gift(fin, map[string]any{"target": "all_customers", "kind": "credit", "amount_minor": 1000, "reason": "test"}); r.errCode() != "forbidden" {
		t.Fatalf("finance gift: %d", r.Code)
	}
	if r := gift(sa, map[string]any{"target": "customer", "target_id": acc, "kind": "codes", "product_id": month, "code_count": 1,
		"reason": "wrong kind"}); r.Code != 422 {
		t.Fatalf("codes to a customer: %d", r.Code)
	}
	active := e.one(t, `SELECT count(*)::text FROM customer_accounts WHERE status = 'ACTIVE'`)
	r = gift(sa, map[string]any{"target": "all_customers", "kind": "credit", "amount_minor": 100_000, "reason": "new year gift"})
	if r.Code != 201 {
		t.Fatalf("credit to all: %d %s", r.Code, r.Body)
	}
	var g struct {
		Recipients int `json:"recipients"`
	}
	r.decode(t, &g)
	if fmt.Sprint(g.Recipients) != active {
		t.Fatalf("recipients %d, active accounts %s", g.Recipients, active)
	}
	if b := e.one(t, `SELECT balance_minor::text FROM wallets WHERE account_id = $1`, acc); b != "600000" {
		t.Fatalf("balance after gift %s", b)
	}
	// A plan gift to one customer extends the bought period.
	before := e.one(t, `SELECT max(ends_at)::text FROM entitlement_grants WHERE account_id = $1`, acc)
	if r := gift(sa, map[string]any{"target": "customer", "target_id": acc, "kind": "plan", "product_id": month, "days": 7,
		"reason": "goodwill"}); r.Code != 201 {
		t.Fatalf("plan gift: %d %s", r.Code, r.Body)
	}
	if got := e.one(t, `SELECT (max(ends_at) - $2::timestamptz)::text FROM entitlement_grants WHERE account_id = $1`, acc, before); got != "7 days" {
		t.Fatalf("gift extension %s", got)
	}
	// Codes to all resellers and credit to one reseller.
	resellers := e.one(t, `SELECT count(*)::text FROM resellers WHERE status = 'ACTIVE'`)
	codesBefore := e.one(t, `SELECT count(*)::text FROM activation_codes`)
	r = gift(sa, map[string]any{"target": "all_resellers", "kind": "codes", "product_id": month, "code_count": 3, "reason": "launch"})
	r.decode(t, &g)
	if r.Code != 201 || fmt.Sprint(g.Recipients) != resellers {
		t.Fatalf("codes to all: %d %s", r.Code, r.Body)
	}
	if got := e.one(t, `SELECT (count(*) - $1::int)::text FROM activation_codes`, codesBefore); got != fmt.Sprint(3*g.Recipients) {
		t.Fatalf("new codes %s", got)
	}
	ridA := e.one(t, `SELECT reseller_id::text FROM staff_users WHERE email = 'owner.alef@example.test'`)
	balA := e.one(t, `SELECT balance_minor::text FROM wallets WHERE reseller_id = $1`, ridA)
	if r := gift(sa, map[string]any{"target": "reseller", "target_id": ridA, "kind": "credit", "amount_minor": 500, "reason": "thanks"}); r.Code != 201 {
		t.Fatalf("credit to a reseller: %d %s", r.Code, r.Body)
	}
	if got := e.one(t, `SELECT (balance_minor - $2::bigint)::text FROM wallets WHERE reseller_id = $1`, ridA, balA); got != "500" {
		t.Fatalf("reseller gift %s", got)
	}
	var gl struct {
		Items []map[string]any `json:"items"`
	}
	sa.req("GET", "/v1/admin/gifts", nil, nil).decode(t, &gl)
	if len(gl.Items) < 4 {
		t.Fatalf("gift history %d", len(gl.Items))
	}
	if _, err := e.pool.Exec(t.Context(), `DELETE FROM gifts`); err == nil {
		t.Fatal("gift history deleted")
	}
}

// TestPrepaidHardening: codes are not kept in idempotent replays, parallel grants do not overlap, paid time cannot be
// revoked by support, and the MFA step stops while the account is locked.
func TestPrepaidHardening(t *testing.T) {
	e := setup(t)
	ow := e.signIn(t, "owner.alef@example.test")
	fin := e.signIn(t, "finance@example.test")
	var np struct {
		ID string `json:"id"`
	}
	fin.req("POST", "/v1/admin/packages", map[string]any{"name_fa": "۳ کد آزمون", "name_en": "3 test codes",
		"product_id": e.one(t, `SELECT id::text FROM products WHERE sku = 'pass.month'`), "code_count": 3,
		"price_minor": 3000, "currency": "IRT", "reason": "hardening test"}, nil).decode(t, &np)
	pkg := np.ID
	key := ikey()
	r := ow.req("POST", "/v1/portal/packages/"+pkg+"/buy", map[string]any{}, key)
	if r.Code != 201 {
		t.Fatalf("buy: %d %s", r.Code, r.Body)
	}
	var b struct {
		Codes []string `json:"codes"`
	}
	r.decode(t, &b)
	if n := e.one(t, `SELECT count(*)::text FROM idempotency_keys WHERE position(convert_to($1, 'UTF8') in response) > 0`, b.Codes[0]); n != "0" {
		t.Fatal("a plain code is kept in the idempotent replay")
	}
	rep := ow.req("POST", "/v1/portal/packages/"+pkg+"/buy", map[string]any{}, key)
	if rep.Hdr.Get("Idempotent-Replayed") != "true" || strings.Contains(string(rep.Body), b.Codes[0]) || !strings.Contains(string(rep.Body), "codes_on_codes_page") {
		t.Fatalf("replay: %d %s", rep.Code, rep.Body)
	}

	// Two codes redeemed at the same moment by one customer: the periods follow each other, none overlaps.
	e.signupVerified(t, "parallel@example.test")
	cust := e.webLogin(t, "parallel@example.test")
	done := make(chan int, 2)
	for _, c := range b.Codes[:2] {
		go func(code string) {
			done <- cust.req("POST", "/v1/customer/redeem", map[string]string{"code": code}, nil).Code
		}(c)
	}
	if a, z := <-done, <-done; a != 200 || z != 200 {
		t.Fatalf("parallel redeems: %d %d", a, z)
	}
	acc := e.one(t, `SELECT id::text FROM customer_accounts WHERE email = 'parallel@example.test'`)
	if n := e.one(t, `SELECT count(DISTINCT starts_at)::text FROM entitlement_grants WHERE account_id = $1`, acc); n != "2" {
		t.Fatalf("parallel grants share a start (%s distinct)", n)
	}
	// Support cannot revoke time paid with a code.
	sup := e.signIn(t, "support@example.test")
	sup.reauth()
	gid := e.one(t, `SELECT id::text FROM entitlement_grants WHERE account_id = $1 LIMIT 1`, acc)
	if r := sup.req("POST", "/v1/admin/grants/"+gid+"/revoke", map[string]any{"reason": "test revoke"}, ikey()); r.Code != 409 {
		t.Fatalf("revoke of paid time: %d %s", r.Code, r.Body)
	}

	// The MFA step refuses even the right code while the account is locked.
	l := e.logins["finance@example.test"]
	c := &client{t: t, e: e, login: l}
	var sv map[string]any
	c.req("POST", "/v1/auth/login", map[string]string{"email": l.Email, "password": l.Password}, nil).decode(t, &sv)
	c.csrf = sv["csrf_token"].(string)
	if _, err := e.pool.Exec(t.Context(), `UPDATE staff_users SET locked_until = $2 WHERE email = $1`, l.Email,
		e.clk.now().Add(time.Hour)); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		e.pool.Exec(context.Background(), `UPDATE staff_users SET locked_until = NULL WHERE email = $1`, l.Email) //nolint:errcheck
	})
	if r := c.req("POST", "/v1/auth/mfa/verify", map[string]string{"code": c.code()}, nil); r.errCode() != "invalid_code" {
		t.Fatalf("MFA while locked: %d %s", r.Code, r.Body)
	}
}

// TestTomanAndDollars: only IRT and USD exist; a customer with both wallets chooses which one pays; a reseller buys a
// package from its dollar wallet; the rial is refused everywhere.
func TestTomanAndDollars(t *testing.T) {
	e := setup(t)
	fin := e.signIn(t, "finance@example.test")
	fin.reauth()
	if r := fin.req("POST", "/v1/admin/wallets/adjust", map[string]any{"account_id": e.one(t, `SELECT id::text FROM customer_accounts LIMIT 1`),
		"amount_minor": 100, "currency": "IRR", "reason": "rial refused"}, ikey()); r.Code != 422 {
		t.Fatalf("IRR accepted: %d %s", r.Code, r.Body)
	}
	e.signupVerified(t, "twowallets@example.test")
	cust := e.webLogin(t, "twowallets@example.test")
	acc := e.one(t, `SELECT id::text FROM customer_accounts WHERE email = 'twowallets@example.test'`)
	for _, c := range []struct {
		cur string
		amt int64
	}{{"IRT", 2_000_000}, {"USD", 1_000}} {
		if r := fin.req("POST", "/v1/admin/wallets/adjust", map[string]any{"account_id": acc, "amount_minor": c.amt, "currency": c.cur,
			"reason": "two wallets"}, ikey()); r.Code != 200 {
			t.Fatalf("credit %s: %d %s", c.cur, r.Code, r.Body)
		}
	}
	var w struct {
		Wallets []struct {
			Currency string `json:"currency"`
			Balance  int64  `json:"balance_minor"`
		} `json:"wallets"`
		Plans []struct {
			SKU    string `json:"sku"`
			Prices []struct {
				Currency string `json:"currency"`
				Price    int64  `json:"price_minor"`
			} `json:"prices"`
		} `json:"plans"`
	}
	cust.req("GET", "/v1/customer/wallet", nil, nil).decode(t, &w)
	if len(w.Wallets) != 2 {
		t.Fatalf("wallets %+v", w.Wallets)
	}
	var usd int64
	for _, p := range w.Plans {
		if p.SKU == "pass.month" {
			for _, x := range p.Prices {
				if x.Currency == "USD" {
					usd = x.Price
				}
			}
		}
	}
	if usd == 0 {
		t.Fatalf("no dollar price in %+v", w.Plans)
	}
	month := e.one(t, `SELECT id::text FROM products WHERE sku = 'pass.month'`)
	if r := cust.req("POST", "/v1/customer/wallet/buy", map[string]string{"product_id": month, "currency": "USD",
		"request_id": "00000000-0000-4000-8000-00000000d01a"}, nil); r.Code != 201 {
		t.Fatalf("buy in dollars: %d %s", r.Code, r.Body)
	}
	if got := e.one(t, `SELECT string_agg(currency || '=' || balance_minor::text, ',' ORDER BY currency) FROM wallets WHERE account_id = $1`, acc); got != fmt.Sprintf("IRT=2000000,USD=%d", 1_000-usd) {
		t.Fatalf("balances %s", got)
	}
	// A reseller pays a package from its dollar wallet.
	ridB := e.one(t, `SELECT reseller_id::text FROM staff_users WHERE email = 'owner.be@example.test'`)
	fin.req("POST", "/v1/admin/wallets/adjust", map[string]any{"reseller_id": ridB, "amount_minor": 50_000, "currency": "USD",
		"reason": "dollar top-up"}, ikey())
	ow := e.signIn(t, "owner.be@example.test")
	pkg := e.one(t, `SELECT id::text FROM reseller_packages WHERE name_en = '10 yearly subscriptions'`)
	r := ow.req("POST", "/v1/portal/packages/"+pkg+"/buy", map[string]any{"currency": "USD"}, ikey())
	if r.Code != 201 || !strings.Contains(string(r.Body), `"currency":"USD"`) {
		t.Fatalf("package in dollars: %d %s", r.Code, r.Body)
	}
	if got := e.one(t, `SELECT balance_minor::text FROM wallets WHERE reseller_id = $1 AND currency = 'USD'`, ridB); got != "32000" {
		t.Fatalf("reseller dollar balance %s", got)
	}
}
