package server

import (
	"context"
	"regexp"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/commission"
)

// Purchases are recorded by finance by hand ("manual" provider): no store or payment provider is connected
// (D24 item 5). Each record is an immutable fact; a refund is another fact; nothing edits paid history.

type purchaseView struct {
	ID          string       `json:"id"`
	AccountID   string       `json:"account_id"`
	ProductID   string       `json:"product_id"`
	ProductSKU  string       `json:"product_sku"`
	Provider    string       `json:"provider"`
	Environment string       `json:"environment"`
	ExternalRef string       `json:"external_ref"`
	AmountMinor int64        `json:"amount_minor"`
	Currency    string       `json:"currency"`
	OccurredAt  time.Time    `json:"occurred_at"`
	ReceivedAt  time.Time    `json:"received_at"`
	Reason      string       `json:"reason"`
	Refunds     []refundView `json:"refunds"`
}

type refundView struct {
	ID          string    `json:"id"`
	AmountMinor int64     `json:"amount_minor"`
	ExternalRef string    `json:"external_ref"`
	OccurredAt  time.Time `json:"occurred_at"`
	Reason      string    `json:"reason"`
}

func (s *Server) listPurchases(ctx context.Context, q querier, accountID string) ([]purchaseView, error) {
	ps, err := collect(ctx, q, `SELECT pu.id, pu.account_id, pu.product_id, p.sku, pu.provider, pu.environment,
		pu.external_ref, pu.amount_minor, pu.currency, pu.occurred_at, pu.received_at, pu.reason
		FROM purchases pu JOIN products p ON p.id = pu.product_id WHERE pu.account_id = $1 ORDER BY pu.occurred_at DESC`,
		[]any{accountID}, func(r pgx.Rows) (purchaseView, error) {
			var v purchaseView
			err := r.Scan(&v.ID, &v.AccountID, &v.ProductID, &v.ProductSKU, &v.Provider, &v.Environment, &v.ExternalRef,
				&v.AmountMinor, &v.Currency, &v.OccurredAt, &v.ReceivedAt, &v.Reason)
			return v, err
		})
	if err != nil {
		return nil, err
	}
	for i := range ps {
		ps[i].Refunds, err = collect(ctx, q, `SELECT id, amount_minor, external_ref, occurred_at, reason FROM refunds
			WHERE purchase_id = $1 ORDER BY occurred_at`, []any{ps[i].ID}, func(r pgx.Rows) (refundView, error) {
			var v refundView
			err := r.Scan(&v.ID, &v.AmountMinor, &v.ExternalRef, &v.OccurredAt, &v.Reason)
			return v, err
		})
		if err != nil {
			return nil, err
		}
	}
	return ps, nil
}

const currencyHint = "IRT (toman) or USD"

var (
	// The panel's currencies (owner decision 2026-12-07): toman (IRT, whole units; the rial is not used anywhere) and
	// US dollars (USD, cents). IRT is not an ISO 4217 code; it is the common code for the toman.
	currencyRe = regexp.MustCompile(`^(IRT|USD)$`)
	extRefRe   = regexp.MustCompile(`^[A-Za-z0-9._:/-]{1,120}$`)
)

type recordPurchaseReq struct {
	ProductID   string    `json:"product_id"`
	Environment string    `json:"environment"`
	ExternalRef string    `json:"external_ref"`
	AmountMinor int64     `json:"amount_minor"`
	Currency    string    `json:"currency"`
	OccurredAt  time.Time `json:"occurred_at"`
	Reason      string    `json:"reason"`
	// DiscountCode is optional; a code linked to a reseller attributes a not yet attributed account to it.
	DiscountCode string `json:"discount_code"`
}

func (s *Server) handleRecordPurchase(c *Ctx) error {
	accountID, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in recordPurchaseReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	in.Currency = strings.ToUpper(in.Currency)
	now := s.now()
	switch {
	case !isUUID(in.ProductID):
		return badRequest("product_id", "invalid id")
	case in.Environment != "sandbox" && in.Environment != "production":
		return badRequest("environment", "sandbox or production")
	case !extRefRe.MatchString(in.ExternalRef):
		return badRequest("external_ref", "1 to 120 letters, digits or . _ : / -")
	case in.AmountMinor <= 0 || in.AmountMinor > 1_000_000_000_000:
		return badRequest("amount_minor", "a positive whole amount in the currency's minor unit")
	case !currencyRe.MatchString(in.Currency):
		return badRequest("currency", currencyHint)
	case in.OccurredAt.IsZero() || in.OccurredAt.After(now.Add(5*time.Minute)) || in.OccurredAt.Before(now.AddDate(-2, 0, 0)):
		return badRequest("occurred_at", "the time of the sale, not in the future and within two years")
	}
	ctx := c.Context()
	acct, err := s.getAccount(ctx, c.Tx, accountID)
	if err != nil {
		return err
	}
	if acct.Status != "ACTIVE" {
		return conflict("only an active account can have a purchase recorded")
	}
	var kind string
	var days *int
	var active bool
	if err := c.Tx.QueryRow(ctx, `SELECT kind, duration_days, active FROM products WHERE id = $1`, in.ProductID).
		Scan(&kind, &days, &active); err != nil {
		if err == pgx.ErrNoRows {
			return badRequest("product_id", "no such product")
		}
		return err
	}
	if !active {
		return badRequest("product_id", "this product is inactive")
	}
	var discountID *string
	if strings.TrimSpace(in.DiscountCode) != "" {
		if discountID, err = s.redeemDiscount(c, in.DiscountCode, in.ProductID, accountID, in.OccurredAt); err != nil {
			return err
		}
	}
	var pid string
	err = c.Tx.QueryRow(ctx, `INSERT INTO purchases (account_id, product_id, provider, environment, external_ref,
		amount_minor, currency, occurred_at, recorded_by, reason, discount_code_id)
		VALUES ($1,$2,'manual',$3,$4,$5,$6,$7,$8,$9,$10) RETURNING id`,
		accountID, in.ProductID, in.Environment, in.ExternalRef, in.AmountMinor, in.Currency, in.OccurredAt, c.User.ID,
		in.Reason, discountID).Scan(&pid)
	if err != nil {
		if ae := mapDBError(err); ae != nil && ae.Code == "conflict" {
			return conflict("this external reference is already recorded")
		}
		return err
	}
	start := in.OccurredAt
	var ends *time.Time
	if days != nil {
		e := start.AddDate(0, 0, *days)
		ends = &e
	}
	if _, err := c.Tx.Exec(ctx, `INSERT INTO entitlement_grants (account_id, product_id, source, purchase_id, starts_at,
		ends_at, reason, created_by) VALUES ($1,$2,'purchase',$3,$4,$5,$6,$7)`, accountID, in.ProductID, pid, start, ends,
		"purchase "+in.ExternalRef, c.User.ID); err != nil {
		return err
	}
	entry, err := s.commissionForSale(c, pid, accountID, in.AmountMinor, in.Currency, in.Environment, in.OccurredAt)
	if err != nil {
		return err
	}
	after := map[string]any{"purchase_id": pid, "amount_minor": in.AmountMinor, "currency": in.Currency,
		"environment": in.Environment, "external_ref": in.ExternalRef, "commission_entry_id": entry,
		"discount_code_id": discountID}
	if err := c.Audit("purchase.record", "customer_account", accountID, in.Reason, nil, after); err != nil {
		return err
	}
	return c.JSON(201, after)
}

// commissionForSale creates the PENDING sale entry when the account is attributed to an active reseller, the
// sale falls inside the attribution window, and commission terms exist. Without owner terms nothing is computed.
func (s *Server) commissionForSale(c *Ctx, purchaseID, accountID string, amount int64, currency, env string,
	occurred time.Time) (*string, error) {
	ctx := c.Context()
	var resellerID string
	var begins, ends time.Time
	var rate *int
	var status string
	err := c.Tx.QueryRow(ctx, `SELECT ra.reseller_id, ra.attributed_at, ra.window_ends_at, r.commission_rate_bps, r.status
		FROM referral_attributions ra JOIN resellers r ON r.id = ra.reseller_id WHERE ra.account_id = $1`, accountID).
		Scan(&resellerID, &begins, &ends, &rate, &status)
	if err == pgx.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	// Only a sale inside [attributed_at, window_ends_at] counts (a small allowance for clock skew at the start).
	if occurred.Before(begins.Add(-5*time.Minute)) || occurred.After(ends) || status == "CLOSED" {
		return nil, nil
	}
	st, err := s.settings(ctx, c.Tx)
	if err != nil {
		return nil, err
	}
	if rate == nil {
		rate = st.CommissionRateBps
	}
	if rate == nil {
		return nil, nil
	}
	amt, err := commission.Amount(amount, *rate)
	if err != nil {
		return nil, err
	}
	var id string
	if err := c.Tx.QueryRow(ctx, `INSERT INTO commission_entries (reseller_id, account_id, purchase_id, kind, environment,
		base_minor, rate_bps, amount_minor, currency, eligible_after) VALUES ($1,$2,$3,'sale',$4,$5,$6,$7,$8,$9) RETURNING id`,
		resellerID, accountID, purchaseID, env, amount, *rate, amt, currency,
		occurred.AddDate(0, 0, st.CommissionHoldDays)).Scan(&id); err != nil {
		return nil, err
	}
	if err := commissionEvent(c, id, nil, commission.Pending, "sale recorded"); err != nil {
		return nil, err
	}
	return &id, nil
}

func commissionEvent(c *Ctx, entryID string, from *commission.State, to commission.State, reason string) error {
	var f *string
	if from != nil {
		x := string(*from)
		f = &x
	}
	_, err := c.Tx.Exec(c.Context(), `INSERT INTO commission_events (entry_id, from_state, to_state, actor_id, reason)
		VALUES ($1,$2,$3,$4,$5)`, entryID, f, string(to), c.actorID(), reason)
	return err
}

type refundReq struct {
	AmountMinor int64     `json:"amount_minor"`
	ExternalRef string    `json:"external_ref"`
	OccurredAt  time.Time `json:"occurred_at"`
	Reason      string    `json:"reason"`
}

// handleRecordRefund records a refund fact. A full refund ends the purchase's entitlement (a revocation fact). The
// commission is reversed if not yet in a payout, or else offset by a negative adjustment entry (append-only).
func (s *Server) handleRecordRefund(c *Ctx) error {
	pid, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in refundReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	now := s.now()
	if !extRefRe.MatchString(in.ExternalRef) {
		return badRequest("external_ref", "1 to 120 letters, digits or . _ : / -")
	}
	if in.OccurredAt.IsZero() || in.OccurredAt.After(now.Add(5*time.Minute)) {
		return badRequest("occurred_at", "the time of the refund, not in the future")
	}
	ctx := c.Context()
	var accountID string
	var amount int64
	if err := c.Tx.QueryRow(ctx, `SELECT account_id, amount_minor FROM purchases WHERE id = $1 FOR SHARE`, pid).
		Scan(&accountID, &amount); err != nil {
		return err
	}
	// Serialise refunds of one purchase.
	if _, err := c.Tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, "refund:"+pid); err != nil {
		return err
	}
	var refunded int64
	if err := c.Tx.QueryRow(ctx, `SELECT coalesce(sum(amount_minor), 0) FROM refunds WHERE purchase_id = $1`, pid).
		Scan(&refunded); err != nil {
		return err
	}
	if in.AmountMinor <= 0 || refunded+in.AmountMinor > amount {
		return badRequest("amount_minor", "more than the amount still refundable")
	}
	var rid string
	if err := c.Tx.QueryRow(ctx, `INSERT INTO refunds (purchase_id, amount_minor, external_ref, occurred_at, recorded_by,
		reason) VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`, pid, in.AmountMinor, in.ExternalRef, in.OccurredAt, c.User.ID,
		in.Reason).Scan(&rid); err != nil {
		if ae := mapDBError(err); ae != nil && ae.Code == "conflict" {
			return conflict("this refund reference is already recorded")
		}
		return err
	}
	full := refunded+in.AmountMinor == amount
	if full {
		if _, err := c.Tx.Exec(ctx, `INSERT INTO entitlement_revocations (grant_id, refund_id, reason, revoked_by)
			SELECT id, $2, 'full refund', $3 FROM entitlement_grants WHERE purchase_id = $1 ON CONFLICT DO NOTHING`,
			pid, rid, c.User.ID); err != nil {
			return err
		}
	}
	adj, err := s.commissionForRefund(c, pid, rid, amount, in.AmountMinor, full)
	if err != nil {
		return err
	}
	after := map[string]any{"refund_id": rid, "amount_minor": in.AmountMinor, "full_refund": full, "commission": adj}
	if err := c.Audit("refund.record", "purchase", pid, in.Reason, map[string]any{"refunded_minor": refunded}, after); err != nil {
		return err
	}
	return c.JSON(201, after)
}

func (s *Server) commissionForRefund(c *Ctx, purchaseID, refundID string, purchaseAmount, refundAmount int64,
	full bool) (map[string]any, error) {
	ctx := c.Context()
	var sale struct {
		id, reseller, account, env, currency string
		amount                               int64
		rate                                 int
		state                                commission.State
		payout                               *string
	}
	err := c.Tx.QueryRow(ctx, `SELECT id, reseller_id, account_id, environment, currency, amount_minor, rate_bps, state,
		payout_id FROM commission_entries WHERE purchase_id = $1 AND kind = 'sale' FOR UPDATE`, purchaseID).
		Scan(&sale.id, &sale.reseller, &sale.account, &sale.env, &sale.currency, &sale.amount, &sale.rate, &sale.state,
			&sale.payout)
	if err == pgx.ErrNoRows {
		return map[string]any{"action": "none"}, nil
	}
	if err != nil {
		return nil, err
	}
	if sale.state == commission.Reversed {
		return map[string]any{"action": "none", "reason": "already reversed"}, nil
	}
	var adjusted int64
	if err := c.Tx.QueryRow(ctx, `SELECT coalesce(sum(amount_minor), 0) FROM commission_entries
		WHERE adjusts_entry_id = $1 AND state <> 'REVERSED'`, sale.id).Scan(&adjusted); err != nil {
		return nil, err
	}
	// A full refund of a sale not yet in a payout (and never adjusted) reverses the entry itself.
	if full && adjusted == 0 && sale.payout == nil && commission.CanTransition(sale.state, commission.Reversed) {
		from := sale.state
		if _, err := c.Tx.Exec(ctx, `UPDATE commission_entries SET state = 'REVERSED', state_changed_at = now()
			WHERE id = $1`, sale.id); err != nil {
			return nil, err
		}
		if err := commissionEvent(c, sale.id, &from, commission.Reversed, "full refund"); err != nil {
			return nil, err
		}
		return map[string]any{"action": "reversed", "entry_id": sale.id}, nil
	}
	amt, err := commission.RefundAdjustment(sale.amount, purchaseAmount, refundAmount, adjusted)
	if err != nil {
		return nil, err
	}
	if amt == 0 {
		return map[string]any{"action": "none", "reason": "zero adjustment"}, nil
	}
	// A deduction is APPROVED at once so it always nets against the reseller's next payout request.
	var id string
	if err := c.Tx.QueryRow(ctx, `INSERT INTO commission_entries (reseller_id, account_id, purchase_id, refund_id,
		adjusts_entry_id, kind, environment, base_minor, rate_bps, amount_minor, currency, eligible_after, state)
		VALUES ($1,$2,$3,$4,$5,'refund_adjustment',$6,$7,$8,$9,$10,$11,'APPROVED') RETURNING id`, sale.reseller,
		sale.account, purchaseID, refundID, sale.id, sale.env, -refundAmount, sale.rate, amt, sale.currency,
		s.now()).Scan(&id); err != nil {
		return nil, err
	}
	if err := commissionEvent(c, id, nil, commission.Approved, "refund adjustment: deducted from the next payout"); err != nil {
		return nil, err
	}
	return map[string]any{"action": "adjustment", "entry_id": id, "amount_minor": amt}, nil
}
