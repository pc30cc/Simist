package server

// Pricing panel (D24 item 9.5): plans and durations (products), regional prices that stay DRAFT until the owner
// approves them (pricing.approve = super_admin), an append-only price history, trial rules, discount codes that can
// be linked to a reseller, and a public pricing view from the same data. No payment provider is connected, so no
// price is charged anywhere; selling in-app access through a store must follow that store's billing rules.

import (
	"regexp"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

type priceHistoryView struct {
	ID          int64     `json:"id"`
	Region      string    `json:"region"`
	Currency    string    `json:"currency"`
	AmountMinor int64     `json:"amount_minor"`
	Status      string    `json:"status"`
	ChangedBy   string    `json:"changed_by"`
	Reason      string    `json:"reason"`
	At          time.Time `json:"at"`
}

func priceHistory(c *Ctx, productID, region, currency string, amount int64, status, reason string) error {
	_, err := c.Tx.Exec(c.Context(), `INSERT INTO price_history (product_id, region, currency, amount_minor, status,
		changed_by, reason, at) VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`, productID, region, currency, amount, status, c.User.ID,
		reason, c.S.now())
	return err
}

func (s *Server) handlePriceHistory(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	items, err := collect(c.Context(), c.Q, `SELECT h.id, h.region, h.currency, h.amount_minor, h.status, u.display_name,
		h.reason, h.at FROM price_history h JOIN staff_users u ON u.id = h.changed_by WHERE h.product_id = $1
		ORDER BY h.id DESC LIMIT 200`, []any{id}, func(r pgx.Rows) (priceHistoryView, error) {
		var v priceHistoryView
		return v, r.Scan(&v.ID, &v.Region, &v.Currency, &v.AmountMinor, &v.Status, &v.ChangedBy, &v.Reason, &v.At)
	})
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

// handleApprovePrice records the owner's approval of one draft price. Approval does not connect any payment.
func (s *Server) handleApprovePrice(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		Region   string `json:"region"`
		Currency string `json:"currency"`
		Reason   string `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	in.Region, in.Currency = strings.ToUpper(in.Region), strings.ToUpper(in.Currency)
	var amount int64
	err = c.Tx.QueryRow(c.Context(), `UPDATE product_prices SET status = 'APPROVED', approved_by = $4, approved_at = $5,
		updated_at = $5 WHERE product_id = $1 AND region = $2 AND currency = $3 AND status = 'DRAFT' RETURNING amount_minor`,
		id, in.Region, in.Currency, c.User.ID, s.now()).Scan(&amount)
	if err == pgx.ErrNoRows {
		return conflict("no draft price for this region and currency")
	}
	if err != nil {
		return err
	}
	if err := priceHistory(c, id, in.Region, in.Currency, amount, "APPROVED", in.Reason); err != nil {
		return err
	}
	if err := c.Audit("pricing.approve", "product", id, in.Reason, map[string]any{"status": "DRAFT"},
		map[string]any{"status": "APPROVED", "region": in.Region, "currency": in.Currency, "amount_minor": amount}); err != nil {
		return err
	}
	ps, err := s.listProducts(c, c.Tx, "id = $1", id)
	if err != nil {
		return err
	}
	return c.JSON(200, ps[0])
}

type trialReq struct {
	Days   int    `json:"days"`
	Active bool   `json:"active"`
	Reason string `json:"reason"`
}

func (s *Server) handlePutTrial(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in trialReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if in.Days < 1 || in.Days > 90 {
		return badRequest("days", "1 to 90 days")
	}
	ctx := c.Context()
	var before map[string]any
	var bd int
	var ba bool
	if c.Tx.QueryRow(ctx, `SELECT days, active FROM trial_rules WHERE product_id = $1`, id).Scan(&bd, &ba) == nil {
		before = map[string]any{"days": bd, "active": ba}
	}
	if _, err := c.Tx.Exec(ctx, `INSERT INTO trial_rules (product_id, days, active, updated_by, updated_at)
		VALUES ($1,$2,$3,$4,$5) ON CONFLICT (product_id) DO UPDATE SET days = EXCLUDED.days, active = EXCLUDED.active,
		updated_by = EXCLUDED.updated_by, updated_at = EXCLUDED.updated_at`, id, in.Days, in.Active, c.User.ID, s.now()); err != nil {
		return err
	}
	if err := c.Audit("pricing.trial", "product", id, in.Reason, before,
		map[string]any{"days": in.Days, "active": in.Active, "eligibility": "new_accounts"}); err != nil {
		return err
	}
	ps, err := s.listProducts(c, c.Tx, "id = $1", id)
	if err != nil {
		return err
	}
	return c.JSON(200, ps[0])
}

// ---- discount codes ----

type discountView struct {
	ID             string     `json:"id"`
	Code           string     `json:"code"`
	Kind           string     `json:"kind"`
	PercentBps     *int       `json:"percent_bps"`
	AmountMinor    *int64     `json:"amount_minor"`
	Currency       *string    `json:"currency"`
	ProductID      *string    `json:"product_id"`
	ProductSKU     *string    `json:"product_sku"`
	ResellerID     *string    `json:"reseller_id"`
	ResellerName   *string    `json:"reseller_name"`
	ValidFrom      time.Time  `json:"valid_from"`
	ValidUntil     *time.Time `json:"valid_until"`
	MaxRedemptions *int       `json:"max_redemptions"`
	Redemptions    int        `json:"redemptions"`
	Active         bool       `json:"active"`
	CreatedAt      time.Time  `json:"created_at"`
}

const discountCols = `d.id, d.code, d.kind, d.percent_bps, d.amount_minor, d.currency, d.product_id, p.sku, d.reseller_id,
	r.display_name, d.valid_from, d.valid_until, d.max_redemptions, d.redemptions, d.active, d.created_at
	FROM discount_codes d LEFT JOIN products p ON p.id = d.product_id LEFT JOIN resellers r ON r.id = d.reseller_id`

func scanDiscount(r pgx.Rows) (discountView, error) {
	var v discountView
	return v, r.Scan(&v.ID, &v.Code, &v.Kind, &v.PercentBps, &v.AmountMinor, &v.Currency, &v.ProductID, &v.ProductSKU,
		&v.ResellerID, &v.ResellerName, &v.ValidFrom, &v.ValidUntil, &v.MaxRedemptions, &v.Redemptions, &v.Active, &v.CreatedAt)
}

func (s *Server) handleListDiscounts(c *Ctx) error {
	items, err := collect(c.Context(), c.Q, `SELECT `+discountCols+` ORDER BY d.created_at DESC LIMIT 500`, nil, scanDiscount)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

var discountCodeRe = regexp.MustCompile(`^[A-Z0-9]{4,24}$`)

type discountReq struct {
	Code           string     `json:"code"`
	Kind           string     `json:"kind"`
	PercentBps     *int       `json:"percent_bps"`
	AmountMinor    *int64     `json:"amount_minor"`
	Currency       *string    `json:"currency"`
	ProductID      *string    `json:"product_id"`
	ResellerID     *string    `json:"reseller_id"`
	ValidFrom      *time.Time `json:"valid_from"`
	ValidUntil     *time.Time `json:"valid_until"`
	MaxRedemptions *int       `json:"max_redemptions"`
	Reason         string     `json:"reason"`
}

func (s *Server) handleCreateDiscount(c *Ctx) error {
	var in discountReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	in.Code = strings.ToUpper(strings.TrimSpace(in.Code))
	if !discountCodeRe.MatchString(in.Code) {
		return badRequest("code", "4 to 24 letters A-Z or digits")
	}
	switch in.Kind {
	case "percent":
		if in.PercentBps == nil || *in.PercentBps < 1 || *in.PercentBps > 10000 || in.AmountMinor != nil {
			return badRequest("percent_bps", "a percentage in basis points 1..10000")
		}
	case "amount":
		if in.AmountMinor == nil || *in.AmountMinor <= 0 || in.Currency == nil || !currencyRe.MatchString(strings.ToUpper(*in.Currency)) || in.PercentBps != nil {
			return badRequest("amount_minor", "a positive amount in IRT (toman) or USD")
		}
		cur := strings.ToUpper(*in.Currency)
		in.Currency = &cur
	default:
		return badRequest("kind", "percent or amount")
	}
	for name, v := range map[string]*string{"product_id": in.ProductID, "reseller_id": in.ResellerID} {
		if v != nil && !isUUID(*v) {
			return badRequest(name, "invalid id")
		}
	}
	from := s.now().Truncate(time.Minute) // a sale recorded in the same minute counts
	if in.ValidFrom != nil {
		from = *in.ValidFrom
	}
	if in.ValidUntil != nil && !in.ValidUntil.After(from) {
		return badRequest("valid_until", "must be after valid_from")
	}
	if in.MaxRedemptions != nil && *in.MaxRedemptions < 1 {
		return badRequest("max_redemptions", "at least 1, or leave empty")
	}
	var id string
	err := c.Tx.QueryRow(c.Context(), `INSERT INTO discount_codes (code, kind, percent_bps, amount_minor, currency,
		product_id, reseller_id, valid_from, valid_until, max_redemptions, created_by) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)
		RETURNING id`, in.Code, in.Kind, in.PercentBps, in.AmountMinor, in.Currency, in.ProductID, in.ResellerID, from,
		in.ValidUntil, in.MaxRedemptions, c.User.ID).Scan(&id)
	if err != nil {
		if ae := mapDBError(err); ae != nil && ae.Code == "conflict" {
			return conflict("this code exists already")
		}
		return err
	}
	items, err := collect(c.Context(), c.Tx, `SELECT `+discountCols+` WHERE d.id = $1`, []any{id}, scanDiscount)
	if err != nil {
		return err
	}
	if err := c.Audit("pricing.discount_create", "discount_code", id, in.Reason, nil, items[0]); err != nil {
		return err
	}
	return c.JSON(201, items[0])
}

func (s *Server) handlePatchDiscount(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		Active     *bool      `json:"active"`
		ValidUntil *time.Time `json:"valid_until"`
		Reason     string     `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	ctx := c.Context()
	before, err := collect(ctx, c.Tx, `SELECT `+discountCols+` WHERE d.id = $1 FOR UPDATE OF d`, []any{id}, scanDiscount)
	if err != nil {
		return err
	}
	if len(before) == 0 {
		return errNotFound
	}
	if in.Active != nil {
		if _, err := c.Tx.Exec(ctx, `UPDATE discount_codes SET active = $2 WHERE id = $1`, id, *in.Active); err != nil {
			return err
		}
	}
	if in.ValidUntil != nil {
		if _, err := c.Tx.Exec(ctx, `UPDATE discount_codes SET valid_until = $2 WHERE id = $1`, id, *in.ValidUntil); err != nil {
			return err
		}
	}
	after, err := collect(ctx, c.Tx, `SELECT `+discountCols+` WHERE d.id = $1`, []any{id}, scanDiscount)
	if err != nil {
		return err
	}
	if err := c.Audit("pricing.discount_update", "discount_code", id, in.Reason, before[0], after[0]); err != nil {
		return err
	}
	return c.JSON(200, after[0])
}

// redeemDiscount validates a code for a manual sale and counts the redemption. A code linked to a reseller
// attributes a not yet attributed account to that reseller (source discount_code).
func (s *Server) redeemDiscount(c *Ctx, code, productID, accountID string, at time.Time) (*string, error) {
	code = strings.ToUpper(strings.TrimSpace(code))
	ctx := c.Context()
	var id string
	var prod, reseller *string
	var from time.Time
	var until *time.Time
	var max *int
	var used int
	var active bool
	err := c.Tx.QueryRow(ctx, `SELECT id, product_id, reseller_id, valid_from, valid_until, max_redemptions, redemptions,
		active FROM discount_codes WHERE code = $1 FOR UPDATE`, code).Scan(&id, &prod, &reseller, &from, &until, &max, &used, &active)
	if err == pgx.ErrNoRows {
		return nil, badRequest("discount_code", "no such discount code")
	}
	if err != nil {
		return nil, err
	}
	switch {
	case !active:
		return nil, badRequest("discount_code", "this discount code is inactive")
	case at.Before(from) || (until != nil && !at.Before(*until)):
		return nil, badRequest("discount_code", "this discount code is not valid at the time of the sale")
	case max != nil && used >= *max:
		return nil, badRequest("discount_code", "this discount code has no redemptions left")
	case prod != nil && *prod != productID:
		return nil, badRequest("discount_code", "this discount code is for another product")
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE discount_codes SET redemptions = redemptions + 1 WHERE id = $1`, id); err != nil {
		return nil, err
	}
	if reseller != nil {
		st, err := s.settings(ctx, c.Tx)
		if err != nil {
			return nil, err
		}
		now := s.now()
		if at.Before(now) {
			now = at
		}
		if _, err := c.Tx.Exec(ctx, `INSERT INTO referral_attributions (account_id, reseller_id, source, consent_shown,
			attributed_at, window_ends_at, recorded_by) VALUES ($1,$2,'discount_code',true,$3,$4,$5)
			ON CONFLICT (account_id) DO NOTHING`, accountID, *reseller, now, now.AddDate(0, 0, st.AttributionWindowDays),
			c.User.ID); err != nil {
			return nil, err
		}
	}
	return &id, nil
}

// ---- public pricing (same data as the panel) ----

type publicPrice struct {
	Region      string `json:"region"`
	Currency    string `json:"currency"`
	AmountMinor int64  `json:"amount_minor"`
	Status      string `json:"status"`
}

type publicPlan struct {
	SKU          string        `json:"sku"`
	NameFA       string        `json:"name_fa"`
	NameEN       string        `json:"name_en"`
	Kind         string        `json:"kind"`
	DurationDays *int          `json:"duration_days"`
	TrialDays    *int          `json:"trial_days"`
	Prices       []publicPrice `json:"prices"`
}

func (s *Server) handlePublicPricing(c *Ctx) error {
	if !s.limiter.allow("pricing-ip:"+c.IPKey, 60, 60, s.now()) {
		return errRateLimited
	}
	ctx := c.Context()
	plans, err := collect(ctx, c.Q, `SELECT p.id, p.sku, p.name_fa, p.name_en, p.kind, p.duration_days,
		(SELECT t.days FROM trial_rules t WHERE t.product_id = p.id AND t.active)
		FROM products p WHERE p.active ORDER BY coalesce(p.duration_days, 100000), p.sku`, nil,
		func(r pgx.Rows) (struct {
			id string
			p  publicPlan
		}, error) {
			var x struct {
				id string
				p  publicPlan
			}
			return x, r.Scan(&x.id, &x.p.SKU, &x.p.NameFA, &x.p.NameEN, &x.p.Kind, &x.p.DurationDays, &x.p.TrialDays)
		})
	if err != nil {
		return err
	}
	out := make([]publicPlan, 0, len(plans))
	for _, x := range plans {
		x.p.Prices, err = collect(ctx, c.Q, `SELECT region, currency, amount_minor, status FROM product_prices
			WHERE product_id = $1 ORDER BY region, currency`, []any{x.id}, func(r pgx.Rows) (publicPrice, error) {
			var v publicPrice
			return v, r.Scan(&v.Region, &v.Currency, &v.AmountMinor, &v.Status)
		})
		if err != nil {
			return err
		}
		out = append(out, x.p)
	}
	b, err := s.branding(ctx, c.Q)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"plans": out, "payment_provider_connected": false, "branding": b})
}
