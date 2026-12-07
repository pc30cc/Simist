package server

import (
	"encoding/json"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// ---------- packages (admin) ----------

type packageView struct {
	ID         string    `json:"id"`
	NameFA     string    `json:"name_fa"`
	NameEN     string    `json:"name_en"`
	ProductID  string    `json:"product_id"`
	ProductSKU string    `json:"product_sku"`
	ProductFA  string    `json:"product_name_fa"`
	ProductEN  string    `json:"product_name_en"`
	Days       *int      `json:"duration_days"`
	CodeCount  int       `json:"code_count"`
	PriceMinor int64     `json:"price_minor"` // in Currency (IRT)
	Currency   string    `json:"currency"`
	PriceUSD   *int64    `json:"price_usd_minor"` // optional dollar price, in cents
	Active     bool      `json:"active"`
	UpdatedAt  time.Time `json:"updated_at"`
}

// priceIn: the package's price in a currency, or false when it has none.
func (p packageView) priceIn(cur string) (int64, bool) {
	switch {
	case cur == p.Currency:
		return p.PriceMinor, true
	case cur == "USD" && p.PriceUSD != nil:
		return *p.PriceUSD, true
	}
	return 0, false
}

func (s *Server) listPackages(c *Ctx, q querier, onlyActive bool, id string) ([]packageView, error) {
	where := "true"
	args := []any{}
	if onlyActive {
		where = "k.active AND p.active"
	}
	if id != "" {
		where += " AND k.id = $1"
		args = append(args, id)
	}
	return collect(c.Context(), q, `SELECT k.id, k.name_fa, k.name_en, k.product_id, p.sku, p.name_fa, p.name_en,
		p.duration_days, k.code_count, k.price_minor, k.currency, k.price_usd_minor, k.active, k.updated_at
		FROM reseller_packages k JOIN products p ON p.id = k.product_id WHERE `+where+`
		ORDER BY k.active DESC, k.price_minor`, args, func(r pgx.Rows) (packageView, error) {
		var v packageView
		return v, r.Scan(&v.ID, &v.NameFA, &v.NameEN, &v.ProductID, &v.ProductSKU, &v.ProductFA, &v.ProductEN, &v.Days,
			&v.CodeCount, &v.PriceMinor, &v.Currency, &v.PriceUSD, &v.Active, &v.UpdatedAt)
	})
}

func (s *Server) handleListPackages(c *Ctx) error {
	items, err := s.listPackages(c, c.Q, false, "")
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

type packageReq struct {
	NameFA     *string `json:"name_fa"`
	NameEN     *string `json:"name_en"`
	ProductID  *string `json:"product_id"`
	CodeCount  *int    `json:"code_count"`
	PriceMinor *int64  `json:"price_minor"`     // toman
	Currency   *string `json:"currency"`        // IRT (the toman price's currency); optional
	PriceUSD   *int64  `json:"price_usd_minor"` // optional dollar price in cents; 0 removes it
	Active     *bool   `json:"active"`
	Reason     string  `json:"reason"`
}

func (in *packageReq) check(c *Ctx, s *Server, create bool) error {
	need := func(ok bool, f string) error {
		if create && !ok {
			return badRequest(f, "required")
		}
		return nil
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	for f, v := range map[string]*string{"name_fa": in.NameFA, "name_en": in.NameEN} {
		if err := need(v != nil, f); err != nil {
			return err
		}
		if v != nil {
			t := strings.TrimSpace(*v)
			if n := utf8.RuneCountInString(t); n < 1 || n > 120 {
				return badRequest(f, "1 to 120 characters")
			}
			*v = t
		}
	}
	if err := need(in.ProductID != nil, "product_id"); err != nil {
		return err
	}
	if in.ProductID != nil {
		if !isUUID(*in.ProductID) {
			return badRequest("product_id", "invalid id")
		}
		p, err := s.product(c, c.Tx, *in.ProductID)
		if err != nil {
			return err
		}
		if !p.Active {
			return badRequest("product_id", "this product is inactive")
		}
	}
	if err := need(in.CodeCount != nil, "code_count"); err != nil {
		return err
	}
	if in.CodeCount != nil && (*in.CodeCount < 1 || *in.CodeCount > 500) {
		return badRequest("code_count", "1 to 500 codes")
	}
	if err := need(in.PriceMinor != nil, "price_minor"); err != nil {
		return err
	}
	if in.PriceMinor != nil {
		if err := validAmount("price_minor", *in.PriceMinor); err != nil {
			return err
		}
	}
	if in.Currency == nil && create {
		irt := "IRT"
		in.Currency = &irt
	}
	if in.Currency != nil {
		v := strings.ToUpper(strings.TrimSpace(*in.Currency))
		if v != "IRT" {
			return badRequest("currency", "a package's main price is in toman (IRT); the dollar price is price_usd_minor")
		}
		*in.Currency = v
	}
	if in.PriceUSD != nil && *in.PriceUSD != 0 {
		if err := validAmount("price_usd_minor", *in.PriceUSD); err != nil {
			return err
		}
	}
	return nil
}

func (s *Server) handleCreatePackage(c *Ctx) error {
	var in packageReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := in.check(c, s, true); err != nil {
		return err
	}
	active := in.Active == nil || *in.Active
	var id string
	var usd *int64
	if in.PriceUSD != nil && *in.PriceUSD > 0 {
		usd = in.PriceUSD
	}
	if err := c.Tx.QueryRow(c.Context(), `INSERT INTO reseller_packages (name_fa, name_en, product_id, code_count,
		price_minor, currency, price_usd_minor, active, created_by) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9) RETURNING id`, *in.NameFA,
		*in.NameEN, *in.ProductID, *in.CodeCount, *in.PriceMinor, *in.Currency, usd, active, c.User.ID).Scan(&id); err != nil {
		return err
	}
	out, err := s.listPackages(c, c.Tx, false, id)
	if err != nil {
		return err
	}
	if err := c.Audit("package.create", "reseller_package", id, in.Reason, nil, out[0]); err != nil {
		return err
	}
	return c.JSON(201, out[0])
}

func (s *Server) handlePatchPackage(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in packageReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := in.check(c, s, false); err != nil {
		return err
	}
	before, err := s.listPackages(c, c.Tx, false, id)
	if err != nil {
		return err
	}
	if len(before) == 0 {
		return errNotFound
	}
	if _, err := c.Tx.Exec(c.Context(), `UPDATE reseller_packages SET name_fa = coalesce($2, name_fa),
		name_en = coalesce($3, name_en), product_id = coalesce($4, product_id), code_count = coalesce($5, code_count),
		price_minor = coalesce($6, price_minor), currency = coalesce($7, currency), active = coalesce($8, active),
		updated_at = $9, price_usd_minor = CASE WHEN $10::bigint IS NULL THEN price_usd_minor
			WHEN $10::bigint = 0 THEN NULL ELSE $10::bigint END WHERE id = $1`, id, in.NameFA, in.NameEN, in.ProductID,
		in.CodeCount, in.PriceMinor, in.Currency, in.Active, s.now(), in.PriceUSD); err != nil {
		return err
	}
	after, err := s.listPackages(c, c.Tx, false, id)
	if err != nil {
		return err
	}
	if err := c.Audit("package.update", "reseller_package", id, in.Reason, before[0], after[0]); err != nil {
		return err
	}
	return c.JSON(200, after[0])
}

// ---------- reseller portal ----------

func (s *Server) handlePortalOverview(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	ctx := c.Context()
	r, err := s.getReseller(ctx, c.Q, rid)
	if err != nil {
		return err
	}
	st, err := s.settings(ctx, c.Q)
	if err != nil {
		return err
	}
	ws, err := s.wallets(c, c.Q, ownerReseller, rid)
	if err != nil {
		return err
	}
	counts, err := s.countCodes(c, c.Q, rid)
	if err != nil {
		return err
	}
	pk, err := s.listPackages(c, c.Q, true, "")
	if err != nil {
		return err
	}
	var openTopups int
	if err := c.Q.QueryRow(ctx, `SELECT count(*) FROM wallet_topup_requests WHERE reseller_id = $1 AND status = 'REQUESTED'`,
		rid).Scan(&openTopups); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{
		"reseller":           map[string]any{"display_name": r.DisplayName, "city": r.City, "status": r.Status},
		"wallet":             walletOrZero(ws, st.DefaultCurrency),
		"wallets":            ws,
		"codes":              counts,
		"low_codes":          counts.Available < 3,
		"packages":           pk,
		"open_topups":        openTopups,
		"code_validity_days": st.CodeValidityDays,
		"redeem_url":         "https://" + st.PublicDomain + "/my/redeem",
		"branding":           st.Branding,
	})
}

// handlePortalBuyPackage spends the reseller's wallet (down to minus its credit limit) and issues the codes.
func (s *Server) handlePortalBuyPackage(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	pid, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		Currency string `json:"currency"` // IRT (default) or USD: which wallet pays
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	ctx := c.Context()
	pk, err := s.listPackages(c, c.Tx, true, pid)
	if err != nil {
		return err
	}
	if len(pk) == 0 {
		return errNotFound
	}
	p := pk[0]
	cur := strings.ToUpper(strings.TrimSpace(in.Currency))
	if cur == "" {
		cur = p.Currency
	}
	price, ok := p.priceIn(cur)
	if !ok {
		return badRequest("currency", "this package has no price in "+cur)
	}
	var status string
	if err := c.Tx.QueryRow(ctx, `SELECT status FROM resellers WHERE id = $1 FOR UPDATE`, rid).Scan(&status); err != nil {
		return err
	}
	if status != "ACTIVE" {
		return &APIError{Status: 409, Code: "reseller_inactive", Message: "this reseller is not active"}
	}
	w, err := s.lockWallet(c, ownerReseller, rid, cur)
	if err != nil {
		return err
	}
	if price > w.AvailableMinor {
		return errInsufficient
	}
	st, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	var oid string
	if err := c.Tx.QueryRow(ctx, `INSERT INTO package_orders (reseller_id, package_id, product_id, code_count, price_minor,
		currency, source, created_by, created_at) VALUES ($1,$2,$3,$4,$5,$6,'purchase',$7,$8) RETURNING id`, rid, p.ID,
		p.ProductID, p.CodeCount, price, cur, c.User.ID, s.now()).Scan(&oid); err != nil {
		return err
	}
	after, err := s.post(c, w.ID, -price, "package_purchase", "", "package: "+p.NameFA, &oid)
	if err != nil {
		return err
	}
	// Integer split; the remainder of an uneven price stays on the first code so refunds add up exactly.
	unit := price / int64(p.CodeCount)
	codes, err := s.issueCodes(c, oid, rid, p.ProductID, p.CodeCount, unit, cur, st.CodeValidityDays)
	if err != nil {
		return err
	}
	if rem := price - unit*int64(p.CodeCount); rem != 0 {
		if _, err := c.Tx.Exec(ctx, `UPDATE activation_codes SET unit_price_minor = unit_price_minor + $2
			WHERE id = (SELECT id FROM activation_codes WHERE order_id = $1 ORDER BY id LIMIT 1)`, oid, rem); err != nil {
			return err
		}
	}
	if err := c.Audit("package.buy", "package_order", oid, "package bought by the reseller", nil, map[string]any{
		"package_id": p.ID, "codes": p.CodeCount, "price_minor": price, "currency": cur,
		"balance_after": after}); err != nil {
		return err
	}
	// The reply carries the codes once; the stored replay copy does not (codes are kept sealed only). A replay
	// answers with the order and points to the codes page.
	replay, err := json.Marshal(map[string]any{"order_id": oid, "codes": []string{}, "codes_count": len(codes),
		"codes_on_codes_page": true, "balance_minor": after, "currency": cur})
	if err != nil {
		return err
	}
	c.idemBody = replay
	return c.JSON(201, map[string]any{"order_id": oid, "codes": codes, "codes_count": len(codes), "balance_minor": after,
		"currency": cur})
}

func (s *Server) handlePortalCodes(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	out, err := s.listCodes(c, rid, strings.ToUpper(c.R.URL.Query().Get("status")), true)
	if err != nil {
		return err
	}
	return c.JSON(200, out)
}

func (s *Server) handlePortalWallet(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	return s.walletReply(c, ownerReseller, rid)
}

func (s *Server) walletReply(c *Ctx, col ownerCol, id string) error {
	st, err := s.settings(c.Context(), c.Q)
	if err != nil {
		return err
	}
	ws, err := s.wallets(c, c.Q, col, id)
	if err != nil {
		return err
	}
	p := c.page()
	entries, total, err := s.walletEntries(c, c.Q, col, id, p.Limit, p.Offset)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"wallet": walletOrZero(ws, st.DefaultCurrency), "wallets": ws,
		"entries": listResult[walletEntryView]{entries, total, p.Limit, p.Offset}})
}

type topupView struct {
	ID             string     `json:"id"`
	Reseller       string     `json:"reseller"`
	ResellerID     string     `json:"reseller_id"`
	AmountMinor    int64      `json:"amount_minor"`
	Currency       string     `json:"currency"`
	Reference      string     `json:"reference"`
	Note           string     `json:"note"`
	Status         string     `json:"status"`
	RequestedAt    time.Time  `json:"requested_at"`
	DecidedAt      *time.Time `json:"decided_at"`
	DecisionReason *string    `json:"decision_reason"`
}

func (s *Server) listTopups(c *Ctx, q querier, where string, args ...any) ([]topupView, error) {
	return collect(c.Context(), q, `SELECT t.id, r.display_name, t.reseller_id, t.amount_minor, t.currency, t.reference,
		t.note, t.status, t.requested_at, t.decided_at, t.decision_reason
		FROM wallet_topup_requests t JOIN resellers r ON r.id = t.reseller_id WHERE `+where+`
		ORDER BY t.requested_at DESC LIMIT 200`, args, func(r pgx.Rows) (topupView, error) {
		var v topupView
		return v, r.Scan(&v.ID, &v.Reseller, &v.ResellerID, &v.AmountMinor, &v.Currency, &v.Reference, &v.Note, &v.Status,
			&v.RequestedAt, &v.DecidedAt, &v.DecisionReason)
	})
}

func (s *Server) handlePortalTopups(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	items, err := s.listTopups(c, c.Q, "t.reseller_id = $1", rid)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

// handlePortalRequestTopup: the reseller reports a transfer; nothing changes until finance approves it.
func (s *Server) handlePortalRequestTopup(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	if !s.limiter.allow("portal-topup:"+rid, 10, 2, s.now()) {
		return errRateLimited
	}
	var in struct {
		AmountMinor int64  `json:"amount_minor"`
		Currency    string `json:"currency"`
		Reference   string `json:"reference"`
		Note        string `json:"note"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := validAmount("amount_minor", in.AmountMinor); err != nil {
		return err
	}
	cur := strings.ToUpper(strings.TrimSpace(in.Currency))
	if cur == "" {
		st, err := s.settings(c.Context(), c.Tx)
		if err != nil {
			return err
		}
		cur = st.DefaultCurrency
	}
	if !currencyRe.MatchString(cur) {
		return badRequest("currency", currencyHint)
	}
	ref, err := refOK("reference", in.Reference, true)
	if err != nil {
		return err
	}
	note := strings.TrimSpace(in.Note)
	if utf8.RuneCountInString(note) > 500 {
		return badRequest("note", "at most 500 characters")
	}
	var open int
	if err := c.Tx.QueryRow(c.Context(), `SELECT count(*) FROM wallet_topup_requests WHERE reseller_id = $1
		AND status = 'REQUESTED'`, rid).Scan(&open); err != nil {
		return err
	}
	if open >= 5 {
		return conflict("five top-up requests are already waiting; wait for finance to check them")
	}
	var id string
	if err := c.Tx.QueryRow(c.Context(), `INSERT INTO wallet_topup_requests (reseller_id, amount_minor, currency, reference,
		note, requested_by, requested_at) VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id`, rid, in.AmountMinor, cur, ref, note,
		c.User.ID, s.now()).Scan(&id); err != nil {
		return err
	}
	if err := c.Audit("wallet.topup_request", "wallet_topup_request", id, "top-up reported by the reseller", nil,
		map[string]any{"amount_minor": in.AmountMinor, "currency": cur, "reference": ref}); err != nil {
		return err
	}
	items, err := s.listTopups(c, c.Tx, "t.id = $1", id)
	if err != nil {
		return err
	}
	return c.JSON(201, items[0])
}

// ---------- admin: wallets, credit, top-ups, codes ----------

func (s *Server) handleAdminResellerWallet(c *Ctx) error {
	rid, err := c.pathID("id")
	if err != nil {
		return err
	}
	if _, err := s.getReseller(c.Context(), c.Q, rid); err != nil {
		return err
	}
	st, err := s.settings(c.Context(), c.Q)
	if err != nil {
		return err
	}
	ws, err := s.wallets(c, c.Q, ownerReseller, rid)
	if err != nil {
		return err
	}
	counts, err := s.countCodes(c, c.Q, rid)
	if err != nil {
		return err
	}
	entries, total, err := s.walletEntries(c, c.Q, ownerReseller, rid, 50, 0)
	if err != nil {
		return err
	}
	topups, err := s.listTopups(c, c.Q, "t.reseller_id = $1", rid)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"wallet": walletOrZero(ws, st.DefaultCurrency), "wallets": ws, "codes": counts,
		"entries": listResult[walletEntryView]{entries, total, 50, 0}, "topups": topups})
}

func (s *Server) handleAdminResellerCodes(c *Ctx) error {
	rid, err := c.pathID("id")
	if err != nil {
		return err
	}
	out, err := s.listCodes(c, rid, strings.ToUpper(c.R.URL.Query().Get("status")), false) // admins see last 4 only
	if err != nil {
		return err
	}
	return c.JSON(200, out)
}

func (s *Server) handleAdminAccountWallet(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	if _, err := s.getAccount(c.Context(), c.Q, id); err != nil {
		return err
	}
	return s.walletReply(c, ownerAccount, id)
}

// handleSetCreditLimit: how far below zero a reseller may buy (0 = no credit). Lowering it below the current debt
// is allowed: it only blocks further purchases until the reseller pays.
func (s *Server) handleSetCreditLimit(c *Ctx) error {
	rid, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		Currency         string `json:"currency"`
		CreditLimitMinor int64  `json:"credit_limit_minor"`
		Reason           string `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	cur := strings.ToUpper(strings.TrimSpace(in.Currency))
	if !currencyRe.MatchString(cur) {
		return badRequest("currency", currencyHint)
	}
	if in.CreditLimitMinor < 0 || in.CreditLimitMinor > 1_000_000_000_000_000 {
		return badRequest("credit_limit_minor", "0 (no credit) or a positive amount")
	}
	if _, err := s.getReseller(c.Context(), c.Tx, rid); err != nil {
		return err
	}
	w, err := s.lockWallet(c, ownerReseller, rid, cur)
	if err != nil {
		return err
	}
	if _, err := c.Tx.Exec(c.Context(), `UPDATE wallets SET credit_limit_minor = $2, updated_at = $3 WHERE id = $1`, w.ID,
		in.CreditLimitMinor, s.now()); err != nil {
		return err
	}
	if err := c.Audit("wallet.credit_limit", "reseller", rid, in.Reason, map[string]any{"credit_limit_minor": w.CreditLimitMinor,
		"currency": cur}, map[string]any{"credit_limit_minor": in.CreditLimitMinor, "currency": cur}); err != nil {
		return err
	}
	w.CreditLimitMinor = in.CreditLimitMinor
	w.AvailableMinor = w.BalanceMinor + w.CreditLimitMinor
	return c.JSON(200, w)
}

// handleWalletAdjust: an admin credits (top-up, correction) or debits a reseller's or a customer's wallet.
func (s *Server) handleWalletAdjust(c *Ctx) error {
	var in struct {
		ResellerID  string `json:"reseller_id"`
		AccountID   string `json:"account_id"`
		AmountMinor int64  `json:"amount_minor"` // positive credits, negative debits
		Currency    string `json:"currency"`
		Reference   string `json:"reference"`
		Reason      string `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if (in.ResellerID == "") == (in.AccountID == "") {
		return badRequest("reseller_id", "give exactly one of reseller_id or account_id")
	}
	abs := in.AmountMinor
	if abs < 0 {
		abs = -abs
	}
	if err := validAmount("amount_minor", abs); err != nil {
		return err
	}
	cur := strings.ToUpper(strings.TrimSpace(in.Currency))
	if !currencyRe.MatchString(cur) {
		return badRequest("currency", currencyHint)
	}
	ref, err := refOK("reference", in.Reference, false)
	if err != nil {
		return err
	}
	ctx := c.Context()
	col, owner, target := ownerReseller, in.ResellerID, "reseller"
	if in.AccountID != "" {
		col, owner, target = ownerAccount, in.AccountID, "customer_account"
	}
	if !isUUID(owner) {
		return badRequest(string(col), "invalid id")
	}
	if col == ownerReseller {
		if _, err := s.getReseller(ctx, c.Tx, owner); err != nil {
			return err
		}
	} else if a, err := s.getAccount(ctx, c.Tx, owner); err != nil {
		return err
	} else if a.Status == "DELETED" {
		return conflict("this account is deleted")
	}
	w, err := s.lockWallet(c, col, owner, cur)
	if err != nil {
		return err
	}
	if in.AmountMinor < 0 && w.AvailableMinor+in.AmountMinor < 0 {
		return errInsufficient
	}
	kind := "admin_credit"
	if in.AmountMinor < 0 {
		kind = "admin_debit"
	}
	after, err := s.post(c, w.ID, in.AmountMinor, kind, ref, in.Reason, nil)
	if err != nil {
		return err
	}
	if err := c.Audit("wallet.adjust", target, owner, in.Reason, map[string]any{"balance_minor": w.BalanceMinor},
		map[string]any{"balance_minor": after, "amount_minor": in.AmountMinor, "currency": cur, "reference": ref}); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"balance_minor": after, "currency": cur})
}

func (s *Server) handleListTopups(c *Ctx) error {
	st := strings.ToUpper(c.R.URL.Query().Get("status"))
	if st == "" {
		st = "REQUESTED"
	}
	if st != "REQUESTED" && st != "APPROVED" && st != "REJECTED" {
		return badRequest("status", "REQUESTED, APPROVED or REJECTED")
	}
	items, err := s.listTopups(c, c.Q, "t.status = $1", st)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

func (s *Server) handleDecideTopup(approve bool) func(*Ctx) error {
	return func(c *Ctx) error {
		id, err := c.pathID("id")
		if err != nil {
			return err
		}
		var in struct {
			Reason string `json:"reason"`
		}
		if err := c.Decode(&in); err != nil {
			return err
		}
		if err := reasonOK(in.Reason); err != nil {
			return err
		}
		ctx := c.Context()
		var rid, cur, ref, status string
		var amount int64
		if err := c.Tx.QueryRow(ctx, `SELECT reseller_id, currency, reference, status, amount_minor FROM wallet_topup_requests
			WHERE id = $1 FOR UPDATE`, id).Scan(&rid, &cur, &ref, &status, &amount); err != nil {
			if err == pgx.ErrNoRows {
				return errNotFound
			}
			return err
		}
		if status != "REQUESTED" {
			return conflict("this request is already decided")
		}
		next := "REJECTED"
		var after *int64
		if approve {
			next = "APPROVED"
			w, err := s.lockWallet(c, ownerReseller, rid, cur)
			if err != nil {
				return err
			}
			b, err := s.post(c, w.ID, amount, "topup", ref, in.Reason, &id)
			if err != nil {
				return err
			}
			after = &b
		}
		if _, err := c.Tx.Exec(ctx, `UPDATE wallet_topup_requests SET status = $2, decided_by = $3, decided_at = $4,
			decision_reason = $5 WHERE id = $1`, id, next, c.User.ID, s.now(), in.Reason); err != nil {
			return err
		}
		if err := c.Audit("wallet.topup_"+strings.ToLower(next), "wallet_topup_request", id, in.Reason,
			map[string]any{"status": status}, map[string]any{"status": next, "balance_after": after}); err != nil {
			return err
		}
		items, err := s.listTopups(c, c.Tx, "t.id = $1", id)
		if err != nil {
			return err
		}
		return c.JSON(200, items[0])
	}
}

func (s *Server) handleDebtors(c *Ctx) error {
	type debtor struct {
		ResellerID string    `json:"reseller_id"`
		Reseller   string    `json:"reseller"`
		Currency   string    `json:"currency"`
		Balance    int64     `json:"balance_minor"`
		Limit      int64     `json:"credit_limit_minor"`
		Since      time.Time `json:"since"`
	}
	// "since": the first entry after the balance was last at or above zero.
	items, err := collect(c.Context(), c.Q, `SELECT r.id, r.display_name, w.currency, w.balance_minor, w.credit_limit_minor,
		coalesce((SELECT min(e.created_at) FROM wallet_entries e WHERE e.wallet_id = w.id AND e.id > coalesce(
			(SELECT max(e2.id) FROM wallet_entries e2 WHERE e2.wallet_id = w.id AND e2.balance_after >= 0), 0)), w.updated_at)
		FROM wallets w JOIN resellers r ON r.id = w.reseller_id WHERE w.balance_minor < 0 ORDER BY w.balance_minor`,
		nil, func(r pgx.Rows) (debtor, error) {
			var d debtor
			return d, r.Scan(&d.ResellerID, &d.Reseller, &d.Currency, &d.Balance, &d.Limit, &d.Since)
		})
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

// handleRefundCodes: unused codes (also expired ones) go back; their price returns to the reseller's wallet.
func (s *Server) handleRefundCodes(c *Ctx) error {
	rid, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		CodeIDs []string `json:"code_ids"`
		Reason  string   `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if len(in.CodeIDs) == 0 || len(in.CodeIDs) > 500 {
		return badRequest("code_ids", "1 to 500 code ids")
	}
	for _, id := range in.CodeIDs {
		if !isUUID(id) {
			return badRequest("code_ids", "invalid id")
		}
	}
	ctx := c.Context()
	type row struct {
		cur   string
		price int64
	}
	rows, err := collect(ctx, c.Tx, `UPDATE activation_codes SET status = 'REFUNDED', refunded_at = $3, refunded_by = $4
		WHERE reseller_id = $1 AND id = ANY($2) AND status = 'AVAILABLE' RETURNING currency, unit_price_minor`,
		[]any{rid, in.CodeIDs, s.now(), c.User.ID}, func(r pgx.Rows) (row, error) {
			var v row
			return v, r.Scan(&v.cur, &v.price)
		})
	if err != nil {
		return err
	}
	if len(rows) != len(in.CodeIDs) {
		return conflict("only this reseller's unused codes can be refunded")
	}
	sums := map[string]int64{}
	for _, r := range rows {
		sums[r.cur] += r.price
	}
	out := map[string]int64{}
	for cur, amount := range sums {
		if amount == 0 { // gifted codes carry no price
			continue
		}
		w, err := s.lockWallet(c, ownerReseller, rid, cur)
		if err != nil {
			return err
		}
		if out[cur], err = s.post(c, w.ID, amount, "code_refund", "", in.Reason, nil); err != nil {
			return err
		}
	}
	if err := c.Audit("codes.refund", "reseller", rid, in.Reason, nil, map[string]any{"codes": len(rows), "refunded": sums}); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"refunded": len(rows), "amounts": sums, "balances": out})
}

// ---------- gifts ----------

type giftReq struct {
	Target      string `json:"target"` // customer | all_customers | reseller | all_resellers
	TargetID    string `json:"target_id"`
	Kind        string `json:"kind"` // credit | plan | codes
	AmountMinor int64  `json:"amount_minor"`
	Currency    string `json:"currency"`
	ProductID   string `json:"product_id"`
	Days        int    `json:"days"`
	CodeCount   int    `json:"code_count"`
	Reason      string `json:"reason"`
}

type giftView struct {
	ID          string    `json:"id"`
	Target      string    `json:"target"`
	TargetID    *string   `json:"target_id"`
	TargetName  string    `json:"target_name"`
	Kind        string    `json:"kind"`
	AmountMinor *int64    `json:"amount_minor"`
	Currency    *string   `json:"currency"`
	ProductSKU  *string   `json:"product_sku"`
	Days        *int      `json:"days"`
	CodeCount   *int      `json:"code_count"`
	Recipients  int       `json:"recipients"`
	Reason      string    `json:"reason"`
	CreatedBy   string    `json:"created_by"`
	CreatedAt   time.Time `json:"created_at"`
}

func (s *Server) listGifts(c *Ctx, q querier, where string, args ...any) ([]giftView, error) {
	return collect(c.Context(), q, `SELECT g.id, g.target, g.target_id,
		coalesce(r.display_name, a.email, ''), g.kind, g.amount_minor, g.currency, p.sku, g.days, g.code_count,
		g.recipients, g.reason, u.display_name, g.created_at
		FROM gifts g JOIN staff_users u ON u.id = g.created_by LEFT JOIN products p ON p.id = g.product_id
		LEFT JOIN resellers r ON g.target = 'reseller' AND r.id = g.target_id
		LEFT JOIN customer_accounts a ON g.target = 'customer' AND a.id = g.target_id
		WHERE `+where+` ORDER BY g.created_at DESC LIMIT 100`, args, func(r pgx.Rows) (giftView, error) {
		var v giftView
		return v, r.Scan(&v.ID, &v.Target, &v.TargetID, &v.TargetName, &v.Kind, &v.AmountMinor, &v.Currency, &v.ProductSKU,
			&v.Days, &v.CodeCount, &v.Recipients, &v.Reason, &v.CreatedBy, &v.CreatedAt)
	})
}

func (s *Server) handleListGifts(c *Ctx) error {
	items, err := s.listGifts(c, c.Q, "true")
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

func (s *Server) handleSendGift(c *Ctx) error {
	var in giftReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	toCustomers := in.Target == "customer" || in.Target == "all_customers"
	single := in.Target == "customer" || in.Target == "reseller"
	switch {
	case in.Target != "customer" && in.Target != "all_customers" && in.Target != "reseller" && in.Target != "all_resellers":
		return badRequest("target", "customer, all_customers, reseller or all_resellers")
	case single && !isUUID(in.TargetID):
		return badRequest("target_id", "choose the recipient")
	case !single && in.TargetID != "":
		return badRequest("target_id", "not used when giving to everyone")
	case in.Kind == "plan" && !toCustomers:
		return badRequest("kind", "a plan gift goes to customers; resellers get codes or credit")
	case in.Kind == "codes" && toCustomers:
		return badRequest("kind", "codes go to resellers; customers get a plan or credit")
	case in.Kind != "credit" && in.Kind != "plan" && in.Kind != "codes":
		return badRequest("kind", "credit, plan or codes")
	}
	ctx := c.Context()
	st, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	var amount, currency, product, days, count any
	var prod productInfo
	switch in.Kind {
	case "credit":
		if err := validAmount("amount_minor", in.AmountMinor); err != nil {
			return err
		}
		in.Currency = strings.ToUpper(strings.TrimSpace(in.Currency))
		if in.Currency == "" {
			in.Currency = st.DefaultCurrency
		}
		if !currencyRe.MatchString(in.Currency) {
			return badRequest("currency", currencyHint)
		}
		amount, currency = in.AmountMinor, in.Currency
	default:
		if !isUUID(in.ProductID) {
			return badRequest("product_id", "choose a product")
		}
		if prod, err = s.product(c, c.Tx, in.ProductID); err != nil {
			return err
		}
		product = in.ProductID
		if in.Kind == "plan" {
			if in.Days < 1 || in.Days > 3660 {
				return badRequest("days", "1 to 3660 days")
			}
			days = in.Days
		} else {
			if in.CodeCount < 1 || in.CodeCount > 100 {
				return badRequest("code_count", "1 to 100 codes per reseller")
			}
			count = in.CodeCount
		}
	}
	var targetID any
	if single {
		targetID = in.TargetID
		if toCustomers {
			a, err := s.getAccount(ctx, c.Tx, in.TargetID)
			if err != nil {
				return err
			}
			if a.Status != "ACTIVE" {
				return conflict("only an active account can receive a gift")
			}
		} else if r, err := s.getReseller(ctx, c.Tx, in.TargetID); err != nil {
			return err
		} else if r.Status != "ACTIVE" {
			return conflict("only an active reseller can receive a gift")
		}
	}
	// The gift row is written last (append-only, with the recipient count); its id is fixed first for references.
	var gid string
	if err := c.Tx.QueryRow(ctx, `SELECT gen_random_uuid()`).Scan(&gid); err != nil {
		return err
	}
	var n int64
	now := s.now()
	reason := "gift: " + strings.TrimSpace(in.Reason)
	switch {
	case in.Kind == "credit":
		col, who := "account_id", `SELECT id FROM customer_accounts WHERE status = 'ACTIVE'`
		if !toCustomers {
			col, who = "reseller_id", `SELECT id FROM resellers WHERE status = 'ACTIVE'`
		}
		if single {
			who += ` AND id = $3`
		}
		args := []any{in.Currency, in.AmountMinor}
		if single {
			args = append(args, in.TargetID)
		}
		if _, err := c.Tx.Exec(ctx, `INSERT INTO wallets (`+col+`, currency) SELECT id, $1 FROM (`+who+`) t
			WHERE $2::bigint > 0 ON CONFLICT DO NOTHING`, args...); err != nil {
			return err
		}
		tag, err := c.Tx.Exec(ctx, `WITH w AS (UPDATE wallets SET balance_minor = balance_minor + $2, updated_at = $4
				WHERE currency = $1 AND `+col+` IN (`+strings.Replace(who, "$3", "$7", 1)+`) RETURNING id, balance_minor)
			INSERT INTO wallet_entries (wallet_id, amount_minor, balance_after, kind, reason, ref_id, created_by, created_at)
			SELECT id, $2, balance_minor, 'gift', $3, $5, $6, $4 FROM w`,
			append([]any{in.Currency, in.AmountMinor, reason, now, gid, c.User.ID}, args[2:]...)...)
		if err != nil {
			return err
		}
		n = tag.RowsAffected()
	case in.Kind == "plan":
		where := "true"
		args := []any{in.ProductID, in.Days, "gift", reason, c.User.ID, now}
		lock := `SELECT id FROM customer_accounts WHERE status = 'ACTIVE' ORDER BY id FOR UPDATE`
		lockArgs := []any{}
		if single {
			where = "a.id = $7"
			args = append(args, in.TargetID)
			lock = `SELECT id FROM customer_accounts WHERE id = $1 FOR UPDATE`
			lockArgs = append(lockArgs, in.TargetID)
		}
		// The same account lock as every other extending grant (grantOne), so a gift and a redeem cannot overlap.
		if _, err := c.Tx.Exec(ctx, lock, lockArgs...); err != nil {
			return err
		}
		tag, err := c.Tx.Exec(ctx, grantSQL+where, args...)
		if err != nil {
			return err
		}
		n = tag.RowsAffected()
	default: // codes to resellers
		q := `SELECT id FROM resellers WHERE status = 'ACTIVE'`
		args := []any{}
		if single {
			q += ` AND id = $1`
			args = append(args, in.TargetID)
		}
		ids, err := collect(ctx, c.Tx, q, args, func(r pgx.Rows) (string, error) {
			var id string
			return id, r.Scan(&id)
		})
		if err != nil {
			return err
		}
		for _, rid := range ids {
			var oid string
			if err := c.Tx.QueryRow(ctx, `INSERT INTO package_orders (reseller_id, product_id, code_count, price_minor,
				currency, source, created_by, created_at) VALUES ($1,$2,$3,0,$4,'gift',$5,$6) RETURNING id`, rid, prod.ID,
				in.CodeCount, st.DefaultCurrency, c.User.ID, now).Scan(&oid); err != nil {
				return err
			}
			if _, err := s.issueCodes(c, oid, rid, prod.ID, in.CodeCount, 0, st.DefaultCurrency, st.CodeValidityDays); err != nil {
				return err
			}
		}
		n = int64(len(ids))
	}
	if n == 0 {
		return conflict("no active recipient")
	}
	if _, err := c.Tx.Exec(ctx, `INSERT INTO gifts (id, target, target_id, kind, amount_minor, currency, product_id, days,
		code_count, recipients, reason, created_by, created_at) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)`,
		gid, in.Target, targetID, in.Kind, amount, currency, product, days, count, n, in.Reason, c.User.ID, now); err != nil {
		return err
	}
	out, err := s.listGifts(c, c.Tx, "g.id = $1", gid)
	if err != nil {
		return err
	}
	if err := c.Audit("gift.send", "gift", gid, in.Reason, nil, out[0]); err != nil {
		return err
	}
	return c.JSON(201, out[0])
}

// ---------- customer website: wallet, redeem, buy with the wallet ----------

// errWebOnly: codes, wallet and purchases live on the website; the apps sell nothing and show no purchase path, so an
// app token is refused on these routes (store rules, ADR-0012 §15).
var errWebOnly = &APIError{Status: 403, Code: "web_only", Message: "this is done on the website, not in the app"}

type planPrice struct {
	Currency   string `json:"currency"`
	PriceMinor int64  `json:"price_minor"`
}

type walletPlan struct {
	ProductID string      `json:"product_id"`
	SKU       string      `json:"sku"`
	NameFA    string      `json:"name_fa"`
	NameEN    string      `json:"name_en"`
	Days      *int        `json:"duration_days"`
	Prices    []planPrice `json:"prices"` // approved prices, one per currency (toman first, then dollars)
}

// plansFor: active products with at least one approved price; per currency the lowest approved price when several
// regions have one.
func (s *Server) plansFor(c *Ctx, q querier, productID string) ([]walletPlan, error) {
	where := "p.active"
	args := []any{}
	if productID != "" {
		where += " AND p.id = $1"
		args = append(args, productID)
	}
	rows, err := collect(c.Context(), q, `SELECT p.id, p.sku, p.name_fa, p.name_en, p.duration_days, pp.currency,
		min(pp.amount_minor) FROM products p JOIN product_prices pp ON pp.product_id = p.id AND pp.status = 'APPROVED'
		WHERE `+where+` GROUP BY p.id, pp.currency ORDER BY p.sku, pp.currency = 'USD', pp.currency`, args,
		func(r pgx.Rows) (struct {
			walletPlan
			planPrice
		}, error) {
			var v struct {
				walletPlan
				planPrice
			}
			return v, r.Scan(&v.ProductID, &v.SKU, &v.NameFA, &v.NameEN, &v.Days, &v.Currency, &v.PriceMinor)
		})
	if err != nil {
		return nil, err
	}
	out := []walletPlan{}
	for _, r := range rows {
		if len(out) == 0 || out[len(out)-1].ProductID != r.ProductID {
			p := r.walletPlan
			p.Prices = nil
			out = append(out, p)
		}
		out[len(out)-1].Prices = append(out[len(out)-1].Prices, r.planPrice)
	}
	return out, nil
}

func (p walletPlan) priceIn(cur string) (int64, bool) {
	for _, x := range p.Prices {
		if x.Currency == cur {
			return x.PriceMinor, true
		}
	}
	return 0, false
}

// handleCustomerWallet: every wallet the customer has (toman, dollars or both), their history and the plans the
// wallets can buy with their prices per currency.
func (s *Server) handleCustomerWallet(c *Ctx) error {
	if c.Cust.Kind != "web" {
		return errWebOnly
	}
	ctx := c.Context()
	st, err := s.settings(ctx, c.Q)
	if err != nil {
		return err
	}
	ws, err := s.wallets(c, c.Q, ownerAccount, c.Cust.ID)
	if err != nil {
		return err
	}
	entries, total, err := s.walletEntries(c, c.Q, ownerAccount, c.Cust.ID, 50, 0)
	if err != nil {
		return err
	}
	for i := range entries {
		entries[i].CreatedBy = "" // staff names are not shown to customers
	}
	plans, err := s.plansFor(c, c.Q, "")
	if err != nil {
		return err
	}
	type pub struct {
		Currency     string `json:"currency"`
		BalanceMinor int64  `json:"balance_minor"`
	}
	list := []pub{}
	for _, w := range ws {
		list = append(list, pub{w.Currency, w.BalanceMinor})
	}
	w := walletOrZero(ws, st.DefaultCurrency)
	return c.JSON(200, map[string]any{"wallet": pub{w.Currency, w.BalanceMinor}, "wallets": list,
		"entries": listResult[walletEntryView]{entries, total, 50, 0}, "plans": plans})
}

func (s *Server) handleCustomerRedeem(c *Ctx) error {
	if c.Cust.Kind != "web" {
		return errWebOnly
	}
	now := s.now()
	if !s.limiter.allow("redeem-ip:"+c.IPKey, 10, 2, now) || !s.limiter.allow("redeem-acct:"+c.Cust.ID, 5, 1, now) {
		return errRateLimited
	}
	var in struct {
		Code string `json:"code"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	norm := normalizeCode(in.Code)
	if len(norm) != 12 {
		return &APIError{Status: 422, Code: "code_invalid", Message: "this code is not valid", Field: "code"}
	}
	ctx := c.Context()
	var id, rid, productID, status string
	var expires time.Time
	err := c.Tx.QueryRow(ctx, `SELECT id, reseller_id, product_id, status, expires_at FROM activation_codes
		WHERE code_hash = $1 FOR UPDATE`, s.codeHash(norm)).Scan(&id, &rid, &productID, &status, &expires)
	switch {
	case err == pgx.ErrNoRows || (err == nil && status == "REFUNDED"):
		return &APIError{Status: 422, Code: "code_invalid", Message: "this code is not valid", Field: "code"}
	case err != nil:
		return err
	case status == "REDEEMED":
		return &APIError{Status: 409, Code: "code_used", Message: "this code has already been used"}
	case !expires.After(now):
		return &APIError{Status: 409, Code: "code_expired", Message: "this code has expired"}
	}
	prod, err := s.product(c, c.Tx, productID)
	if err != nil {
		return err
	}
	gid, starts, ends, err := s.grantOne(c, c.Cust.ID, productID, prod.Days, "activation_code", "activation code")
	if err != nil {
		return err
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE activation_codes SET status = 'REDEEMED', redeemed_by = $2, redeemed_at = $3,
		grant_id = $4 WHERE id = $1`, id, c.Cust.ID, now, gid); err != nil {
		return err
	}
	if err := c.Audit("code.redeem", "customer_account", c.Cust.ID, "activation code redeemed on the website", nil,
		map[string]any{"code_id": id, "reseller_id": rid, "grant_id": gid}); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"product_sku": prod.SKU, "product_name_fa": prod.NameFA, "product_name_en": prod.NameEN,
		"starts_at": starts, "ends_at": ends})
}

func (s *Server) handleCustomerBuy(c *Ctx) error {
	if c.Cust.Kind != "web" {
		return errWebOnly
	}
	if !s.limiter.allow("wallet-buy:"+c.Cust.ID, 5, 2, s.now()) {
		return errRateLimited
	}
	var in struct {
		ProductID string `json:"product_id"`
		RequestID string `json:"request_id"` // chosen by the page once per purchase; a repeat is answered, not charged
		Currency  string `json:"currency"`   // which wallet pays: IRT or USD (default: the default currency)
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if !isUUID(in.ProductID) {
		return badRequest("product_id", "choose a plan")
	}
	if !isUUID(in.RequestID) {
		return badRequest("request_id", "a UUID chosen once per purchase")
	}
	ctx := c.Context()
	st, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	plans, err := s.plansFor(c, c.Tx, in.ProductID)
	if err != nil {
		return err
	}
	if len(plans) == 0 {
		return badRequest("product_id", "this plan cannot be bought with the wallet")
	}
	p := plans[0]
	cur := strings.ToUpper(strings.TrimSpace(in.Currency))
	if cur == "" {
		cur = st.DefaultCurrency
	}
	if !currencyRe.MatchString(cur) {
		return badRequest("currency", currencyHint)
	}
	price, ok := p.priceIn(cur)
	if !ok {
		return badRequest("currency", "this plan has no approved price in "+cur)
	}
	w, err := s.lockWallet(c, ownerAccount, c.Cust.ID, cur)
	if err != nil {
		return err
	}
	ref := "buy:" + strings.ToLower(in.RequestID)
	// The wallet row is locked, so an earlier request with the same id has either committed (seen here) or not run.
	var done bool
	if err := c.Tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM wallet_entries WHERE wallet_id = $1 AND kind = 'plan_purchase'
		AND reference = $2)`, w.ID, ref).Scan(&done); err != nil {
		return err
	}
	if done {
		return c.JSON(200, map[string]any{"already_done": true, "balance_minor": w.BalanceMinor, "currency": cur})
	}
	if w.BalanceMinor < price {
		return errInsufficient
	}
	gid, starts, ends, err := s.grantOne(c, c.Cust.ID, p.ProductID, p.Days, "wallet", "bought with the wallet")
	if err != nil {
		return err
	}
	after, err := s.post(c, w.ID, -price, "plan_purchase", ref, "plan bought on the website: "+p.SKU, &gid)
	if err != nil {
		return err
	}
	if err := c.Audit("wallet.buy_plan", "customer_account", c.Cust.ID, "plan bought with the wallet", nil,
		map[string]any{"product_id": p.ProductID, "price_minor": price, "currency": cur, "grant_id": gid}); err != nil {
		return err
	}
	return c.JSON(201, map[string]any{"product_sku": p.SKU, "starts_at": starts, "ends_at": ends, "balance_minor": after,
		"currency": cur})
}
