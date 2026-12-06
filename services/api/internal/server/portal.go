package server

import (
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/authz"
)

// Reseller portal. The reseller is always the caller's own (from the session); no portal route accepts a reseller
// or account id, so one shop can never read another shop's data or any customer's private data.

func (c *Ctx) resellerID() (string, error) {
	if c.User == nil || c.User.ResellerID == nil || !c.User.Role.IsReseller() {
		return "", errForbidden
	}
	return *c.User.ResellerID, nil
}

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
	rate := r.CommissionRateBps
	if rate == nil {
		rate = st.CommissionRateBps
	}
	var customers, active int
	if err := c.Q.QueryRow(ctx, `SELECT count(*), count(*) FILTER (WHERE window_ends_at > now()) FROM referral_attributions
		WHERE reseller_id = $1`, rid).Scan(&customers, &active); err != nil {
		return err
	}
	out := map[string]any{
		"reseller": map[string]any{"display_name": r.DisplayName, "city": r.City, "status": r.Status,
			"referral_code": r.ReferralCode},
		"referral_url":            "https://" + st.PublicDomain + "/r/" + r.ReferralCode,
		"attribution_window_days": st.AttributionWindowDays,
		"commission_hold_days":    st.CommissionHoldDays,
		"commission_rate_bps":     rate,
		"commission_base":         st.CommissionBase,
		"customers":               customers,
		"customers_in_window":     active,
		"branding":                st.Branding,
	}
	if authz.Allowed(c.User.Role, authz.PortalFinance) {
		b, err := s.balances(ctx, c.Q, rid)
		if err != nil {
			return err
		}
		out["balances"] = b
	}
	return c.JSON(200, out)
}

type portalCustomer struct {
	Customer     string    `json:"customer"`
	Source       string    `json:"source"`
	AttributedAt time.Time `json:"attributed_at"`
	WindowEndsAt time.Time `json:"window_ends_at"`
	Entitled     bool      `json:"entitled"`
	Purchases    int       `json:"purchases"`
}

func (s *Server) handlePortalCustomers(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	p := c.page()
	ctx := c.Context()
	var total int
	if err := c.Q.QueryRow(ctx, `SELECT count(*) FROM referral_attributions WHERE reseller_id = $1`, rid).Scan(&total); err != nil {
		return err
	}
	items, err := collect(ctx, c.Q, `SELECT a.email, ra.source, ra.attributed_at, ra.window_ends_at,
		EXISTS (SELECT 1 FROM entitlement_grants g WHERE g.account_id = a.id AND g.starts_at <= now()
			AND (g.ends_at IS NULL OR g.ends_at > now())
			AND NOT EXISTS (SELECT 1 FROM entitlement_revocations v WHERE v.grant_id = g.id)),
		(SELECT count(*) FROM purchases pu WHERE pu.account_id = a.id AND pu.occurred_at <= ra.window_ends_at)
		FROM referral_attributions ra JOIN customer_accounts a ON a.id = ra.account_id
		WHERE ra.reseller_id = $1 ORDER BY ra.attributed_at DESC LIMIT $2 OFFSET $3`, []any{rid, p.Limit, p.Offset},
		func(r pgx.Rows) (portalCustomer, error) {
			var v portalCustomer
			var email string
			err := r.Scan(&email, &v.Source, &v.AttributedAt, &v.WindowEndsAt, &v.Entitled, &v.Purchases)
			v.Customer = maskEmail(email)
			return v, err
		})
	if err != nil {
		return err
	}
	return c.JSON(200, listResult[portalCustomer]{items, total, p.Limit, p.Offset})
}

// handlePortalRegister registers a customer at the shop with the customer's visible consent. The reply is the same
// whether or not the email already had an account, so a shop cannot probe which emails are customers. An
// existing account is never re-attributed (first touch).
func (s *Server) handlePortalRegister(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	if !s.limiter.allow("portal-register:"+rid, 30, 10, s.now()) {
		return errRateLimited
	}
	var in struct {
		Email        string `json:"email"`
		Locale       string `json:"locale"`
		ConsentShown bool   `json:"consent_shown"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if !in.ConsentShown {
		return badRequest("consent_shown", "show the customer the referral notice and confirm it")
	}
	_, err = s.createAccount(c, in.Email, in.Locale, "reseller", &rid, "reseller_registered")
	if ae, ok := err.(*APIError); ok && ae.Code == "conflict" {
		err = nil
	} else if err != nil {
		return err
	} else if err := c.Audit("portal.customer_registered", "reseller", rid, "customer registered at the shop with consent",
		nil, map[string]any{"customer": maskEmail(strings.ToLower(strings.TrimSpace(in.Email)))}); err != nil {
		return err
	}
	return c.JSON(202, map[string]string{"result": "accepted"})
}

func (s *Server) handlePortalCommissions(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	p := c.page()
	where, args, err := entryFilter(c, []string{"e.reseller_id = $1"}, []any{rid})
	if err != nil {
		return err
	}
	items, total, err := s.listEntries(c.Context(), c.Q, strings.Join(where, " AND "), args, p.Limit, p.Offset, false)
	if err != nil {
		return err
	}
	return c.JSON(200, listResult[entryView]{items, total, p.Limit, p.Offset})
}

func (s *Server) handlePortalStatement(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	return s.statementCSV(c, rid, false)
}

func (s *Server) handlePortalPayouts(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	items, err := s.listPayouts(c.Context(), c.Q, "p.reseller_id = $1", rid)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

// handlePortalRequestPayout bundles every APPROVED production entry of one currency (negative adjustments
// included). Sandbox entries are never payable.
func (s *Server) handlePortalRequestPayout(c *Ctx) error {
	rid, err := c.resellerID()
	if err != nil {
		return err
	}
	var in struct {
		Currency string `json:"currency"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	cur := strings.ToUpper(in.Currency)
	if !currencyRe.MatchString(cur) {
		return badRequest("currency", "an ISO 4217 code")
	}
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `SELECT 1 FROM resellers WHERE id = $1 FOR UPDATE`, rid); err != nil {
		return err
	}
	ids, err := collect(ctx, c.Tx, `SELECT id FROM commission_entries WHERE reseller_id = $1 AND currency = $2
		AND environment = 'production' AND state = 'APPROVED' AND payout_id IS NULL ORDER BY id FOR UPDATE`,
		[]any{rid, cur}, func(r pgx.Rows) (string, error) {
			var id string
			return id, r.Scan(&id)
		})
	if err != nil {
		return err
	}
	var total int64
	if err := c.Tx.QueryRow(ctx, `SELECT coalesce(sum(amount_minor), 0) FROM commission_entries WHERE id = ANY($1)`, ids).
		Scan(&total); err != nil {
		return err
	}
	if total <= 0 {
		return conflict("no approved balance to request in this currency")
	}
	var pid string
	if err := c.Tx.QueryRow(ctx, `INSERT INTO payout_requests (reseller_id, amount_minor, currency, requested_by)
		VALUES ($1,$2,$3,$4) RETURNING id`, rid, total, cur, c.User.ID).Scan(&pid); err != nil {
		if ae := mapDBError(err); ae != nil && ae.Code == "conflict" {
			return conflict("a payout request in this currency is already open")
		}
		return err
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE commission_entries SET payout_id = $1 WHERE id = ANY($2)`, pid, ids); err != nil {
		return err
	}
	if err := c.Audit("payout.request", "payout_request", pid, "payout requested by the reseller", nil,
		map[string]any{"amount_minor": total, "currency": cur, "entries": len(ids)}); err != nil {
		return err
	}
	items, err := s.listPayouts(ctx, c.Tx, "p.id = $1", pid)
	if err != nil {
		return err
	}
	return c.JSON(201, items[0])
}
