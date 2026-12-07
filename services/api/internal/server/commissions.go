package server

import (
	"bytes"
	"context"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/commission"
	"github.com/pc30cc/simist/services/api/internal/csvexport"
)

type entryView struct {
	ID            string    `json:"id"`
	ResellerID    string    `json:"reseller_id"`
	ResellerName  string    `json:"reseller_name"`
	Customer      string    `json:"customer"` // masked email; never the full address in reseller views
	AccountID     *string   `json:"account_id,omitempty"`
	Kind          string    `json:"kind"`
	Environment   string    `json:"environment"`
	BaseMinor     int64     `json:"base_minor"`
	RateBps       int       `json:"rate_bps"`
	AmountMinor   int64     `json:"amount_minor"`
	Currency      string    `json:"currency"`
	State         string    `json:"state"`
	EligibleAfter time.Time `json:"eligible_after"`
	PayoutID      *string   `json:"payout_id"`
	CreatedAt     time.Time `json:"created_at"`
}

// maskEmail keeps the first character and the domain: s***@example.com.
func maskEmail(e string) string {
	local, domain, ok := strings.Cut(e, "@")
	if !ok || local == "" {
		return "***"
	}
	r := []rune(local)
	return string(r[0]) + "***@" + domain
}

func (s *Server) listEntries(ctx context.Context, q querier, where string, args []any, limit, offset int, admin bool) ([]entryView, int, error) {
	var total int
	if err := q.QueryRow(ctx, `SELECT count(*) FROM commission_entries e WHERE `+where, args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	args = append(args, limit, offset)
	items, err := collect(ctx, q, `SELECT e.id, e.reseller_id, r.display_name, a.email, e.account_id, e.kind, e.environment,
		e.base_minor, e.rate_bps, e.amount_minor, e.currency, e.state, e.eligible_after, e.payout_id, e.created_at
		FROM commission_entries e JOIN resellers r ON r.id = e.reseller_id JOIN customer_accounts a ON a.id = e.account_id
		WHERE `+where+` ORDER BY e.created_at DESC, e.id LIMIT $`+itoa(len(args)-1)+` OFFSET $`+itoa(len(args)), args,
		func(r pgx.Rows) (entryView, error) {
			var v entryView
			var email, acct string
			err := r.Scan(&v.ID, &v.ResellerID, &v.ResellerName, &email, &acct, &v.Kind, &v.Environment, &v.BaseMinor,
				&v.RateBps, &v.AmountMinor, &v.Currency, &v.State, &v.EligibleAfter, &v.PayoutID, &v.CreatedAt)
			v.Customer = maskEmail(email)
			if admin {
				v.AccountID = &acct
			}
			return v, err
		})
	return items, total, err
}

func entryFilter(c *Ctx, where []string, args []any) ([]string, []any, error) {
	v := c.R.URL.Query()
	if st := v.Get("state"); st != "" {
		if !commission.Valid(commission.State(st)) {
			return nil, nil, badRequest("state", "unknown state")
		}
		args = append(args, st)
		where = append(where, "e.state = $"+itoa(len(args)))
	}
	if env := v.Get("environment"); env != "" {
		args = append(args, env)
		where = append(where, "e.environment = $"+itoa(len(args)))
	}
	return where, args, nil
}

func (s *Server) handleAdminListCommissions(c *Ctx) error {
	p := c.page()
	where, args, err := entryFilter(c, []string{"true"}, nil)
	if err != nil {
		return err
	}
	if rid := c.R.URL.Query().Get("reseller_id"); rid != "" {
		if !isUUID(rid) {
			return badRequest("reseller_id", "invalid id")
		}
		args = append(args, rid)
		where = append(where, "e.reseller_id = $"+itoa(len(args)))
	}
	items, total, err := s.listEntries(c.Context(), c.Q, strings.Join(where, " AND "), args, p.Limit, p.Offset, true)
	if err != nil {
		return err
	}
	return c.JSON(200, listResult[entryView]{items, total, p.Limit, p.Offset})
}

type balanceView struct {
	Environment string `json:"environment"`
	Currency    string `json:"currency"`
	State       string `json:"state"`
	AmountMinor int64  `json:"amount_minor"`
	Count       int    `json:"count"`
}

func (s *Server) balances(ctx context.Context, q querier, resellerID string) ([]balanceView, error) {
	return collect(ctx, q, `SELECT environment, currency, state, sum(amount_minor), count(*) FROM commission_entries
		WHERE reseller_id = $1 GROUP BY 1, 2, 3 ORDER BY 1, 2, 3`, []any{resellerID}, func(r pgx.Rows) (balanceView, error) {
		var b balanceView
		err := r.Scan(&b.Environment, &b.Currency, &b.State, &b.AmountMinor, &b.Count)
		return b, err
	})
}

type entryIDsReq struct {
	EntryIDs []string `json:"entry_ids"`
	Reason   string   `json:"reason"`
}

// transition moves one entry, checking the state machine, and records the event.
func transition(c *Ctx, id string, to commission.State, reason string, extraWhere string) error {
	var from commission.State
	var payout *string
	if err := c.Tx.QueryRow(c.Context(), `SELECT state, payout_id FROM commission_entries WHERE id = $1 `+extraWhere+` FOR UPDATE`, id).
		Scan(&from, &payout); err != nil {
		return err
	}
	if !commission.CanTransition(from, to) {
		return conflict("entry " + id + " cannot move from " + string(from) + " to " + string(to))
	}
	if to == commission.Reversed && payout != nil {
		return conflict("entry " + id + " is in a payout request; reject the payout first")
	}
	if _, err := c.Tx.Exec(c.Context(), `UPDATE commission_entries SET state = $2, state_changed_at = now() WHERE id = $1`,
		id, string(to)); err != nil {
		return err
	}
	return commissionEvent(c, id, &from, to, reason)
}

func (s *Server) handleApproveCommissions(c *Ctx) error {
	var in entryIDsReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if len(in.EntryIDs) == 0 || len(in.EntryIDs) > 500 {
		return badRequest("entry_ids", "1 to 500 entries")
	}
	for _, id := range in.EntryIDs {
		if !isUUID(id) {
			return badRequest("entry_ids", "invalid id")
		}
		if err := transition(c, id, commission.Approved, in.Reason, ""); err != nil {
			return err
		}
	}
	if err := c.Audit("commission.approve", "commission_entries", strconv.Itoa(len(in.EntryIDs))+" entries", in.Reason,
		map[string]any{"state": "ELIGIBLE"}, map[string]any{"state": "APPROVED", "entry_ids": in.EntryIDs}); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"approved": len(in.EntryIDs)})
}

func (s *Server) handleReverseCommission(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in reasonReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if err := transition(c, id, commission.Reversed, in.Reason, ""); err != nil {
		return err
	}
	if err := c.Audit("commission.reverse", "commission_entry", id, in.Reason, nil, map[string]any{"state": "REVERSED"}); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"id": id, "state": "REVERSED"})
}

// ---- payouts: requested by the reseller owner, decided and paid by finance by hand; never automatic ----

type payoutView struct {
	ID            string     `json:"id"`
	ResellerID    string     `json:"reseller_id"`
	ResellerName  string     `json:"reseller_name"`
	Status        string     `json:"status"`
	AmountMinor   int64      `json:"amount_minor"`
	Currency      string     `json:"currency"`
	RequestedAt   time.Time  `json:"requested_at"`
	DecidedAt     *time.Time `json:"decided_at"`
	PaidReference *string    `json:"paid_reference"`
	PaidAt        *time.Time `json:"paid_at"`
	Note          string     `json:"note"`
	EntryCount    int        `json:"entry_count"`
}

func (s *Server) listPayouts(ctx context.Context, q querier, where string, args ...any) ([]payoutView, error) {
	return collect(ctx, q, `SELECT p.id, p.reseller_id, r.display_name, p.status, p.amount_minor, p.currency,
		p.requested_at, p.decided_at, p.paid_reference, p.paid_at, p.note,
		(SELECT count(*) FROM commission_entries e WHERE e.payout_id = p.id)
		FROM payout_requests p JOIN resellers r ON r.id = p.reseller_id WHERE `+where+` ORDER BY p.requested_at DESC LIMIT 200`,
		args, func(r pgx.Rows) (payoutView, error) {
			var v payoutView
			err := r.Scan(&v.ID, &v.ResellerID, &v.ResellerName, &v.Status, &v.AmountMinor, &v.Currency, &v.RequestedAt,
				&v.DecidedAt, &v.PaidReference, &v.PaidAt, &v.Note, &v.EntryCount)
			return v, err
		})
}

func (s *Server) handleAdminListPayouts(c *Ctx) error {
	where, args := "true", []any{}
	if st := c.R.URL.Query().Get("status"); st != "" {
		where, args = "p.status = $1", []any{st}
	}
	items, err := s.listPayouts(c.Context(), c.Q, where, args...)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

func (s *Server) lockPayout(c *Ctx, id string) (payoutView, error) {
	if _, err := c.Tx.Exec(c.Context(), `SELECT 1 FROM payout_requests WHERE id = $1 FOR UPDATE`, id); err != nil {
		return payoutView{}, err
	}
	items, err := s.listPayouts(c.Context(), c.Tx, "p.id = $1", id)
	if err != nil {
		return payoutView{}, err
	}
	if len(items) == 0 {
		return payoutView{}, errNotFound
	}
	return items[0], nil
}

func (s *Server) payoutEntries(c *Ctx, payoutID string) ([]string, error) {
	return collect(c.Context(), c.Tx, `SELECT id FROM commission_entries WHERE payout_id = $1 ORDER BY id FOR UPDATE`,
		[]any{payoutID}, func(r pgx.Rows) (string, error) {
			var id string
			err := r.Scan(&id)
			return id, err
		})
}

func (s *Server) payoutDecision(c *Ctx, action string, apply func(p payoutView, entries []string, body map[string]string) (map[string]any, error)) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in map[string]string
	if err := c.Decode(&in); err != nil {
		return err
	}
	for k := range in {
		if k != "reason" && k != "paid_reference" {
			return badRequest(k, "unknown field")
		}
	}
	if err := reasonOK(in["reason"]); err != nil {
		return err
	}
	before, err := s.lockPayout(c, id)
	if err != nil {
		return err
	}
	entries, err := s.payoutEntries(c, id)
	if err != nil {
		return err
	}
	extra, err := apply(before, entries, in)
	if err != nil {
		return err
	}
	after, err := s.lockPayout(c, id)
	if err != nil {
		return err
	}
	if err := c.Audit(action, "payout_request", id, in["reason"], before, map[string]any{"payout": after, "detail": extra}); err != nil {
		return err
	}
	return c.JSON(200, after)
}

func (s *Server) handleApprovePayout(c *Ctx) error {
	return s.payoutDecision(c, "payout.approve", func(p payoutView, entries []string, in map[string]string) (map[string]any, error) {
		if p.Status != "REQUESTED" {
			return nil, conflict("only a REQUESTED payout can be approved")
		}
		for _, e := range entries {
			if err := transition(c, e, commission.Payable, "payout approved", ""); err != nil {
				return nil, err
			}
		}
		_, err := c.Tx.Exec(c.Context(), `UPDATE payout_requests SET status = 'APPROVED', decided_by = $2, decided_at = now(),
			note = $3 WHERE id = $1`, p.ID, c.User.ID, in["reason"])
		return map[string]any{"entries": len(entries)}, err
	})
}

func (s *Server) handleRejectPayout(c *Ctx) error {
	return s.payoutDecision(c, "payout.reject", func(p payoutView, entries []string, in map[string]string) (map[string]any, error) {
		if p.Status != "REQUESTED" && p.Status != "APPROVED" {
			return nil, conflict("only an open payout can be rejected")
		}
		ctx := c.Context()
		for _, e := range entries {
			if p.Status == "APPROVED" {
				if err := transition(c, e, commission.Approved, "payout rejected", ""); err != nil {
					return nil, err
				}
			}
			if _, err := c.Tx.Exec(ctx, `UPDATE commission_entries SET payout_id = NULL WHERE id = $1`, e); err != nil {
				return nil, err
			}
		}
		_, err := c.Tx.Exec(ctx, `UPDATE payout_requests SET status = 'REJECTED', decided_by = $2, decided_at = now(),
			note = $3 WHERE id = $1`, p.ID, c.User.ID, in["reason"])
		return map[string]any{"entries_released": len(entries)}, err
	})
}

// handleMarkPayoutPaid records a transfer that a person made outside this system. Nothing here moves money.
func (s *Server) handleMarkPayoutPaid(c *Ctx) error {
	return s.payoutDecision(c, "payout.mark_paid", func(p payoutView, entries []string, in map[string]string) (map[string]any, error) {
		if p.Status != "APPROVED" {
			return nil, conflict("only an APPROVED payout can be marked paid")
		}
		ref := strings.TrimSpace(in["paid_reference"])
		if !extRefRe.MatchString(ref) {
			return nil, badRequest("paid_reference", "the transfer reference: 1 to 120 letters, digits or . _ : / -")
		}
		for _, e := range entries {
			if err := transition(c, e, commission.Paid, "manual transfer recorded", ""); err != nil {
				return nil, err
			}
		}
		_, err := c.Tx.Exec(c.Context(), `UPDATE payout_requests SET status = 'PAID', paid_reference = $2, paid_at = now()
			WHERE id = $1`, p.ID, ref)
		return map[string]any{"entries": len(entries), "paid_reference": ref}, err
	})
}

// ---- statements ----

func parseRange(c *Ctx) (time.Time, time.Time, error) {
	v := c.R.URL.Query()
	from, to := time.Unix(0, 0).UTC(), c.S.now().Add(time.Minute)
	var err error
	if f := v.Get("from"); f != "" {
		if from, err = time.Parse("2006-01-02", f); err != nil {
			return from, to, badRequest("from", "YYYY-MM-DD")
		}
	}
	if t := v.Get("to"); t != "" {
		if to, err = time.Parse("2006-01-02", t); err != nil {
			return from, to, badRequest("to", "YYYY-MM-DD")
		}
		to = to.AddDate(0, 0, 1)
	}
	return from, to, nil
}

func (s *Server) statementCSV(c *Ctx, resellerID string, admin bool) error {
	from, to, err := parseRange(c)
	if err != nil {
		return err
	}
	items, _, err := s.listEntries(c.Context(), c.Q, `e.reseller_id = $1 AND e.created_at >= $2 AND e.created_at < $3`,
		[]any{resellerID, from, to}, 100000, 0, admin)
	if err != nil {
		return err
	}
	rows := make([][]string, 0, len(items))
	for _, e := range items {
		payout := ""
		if e.PayoutID != nil {
			payout = *e.PayoutID
		}
		rows = append(rows, []string{e.ID, e.CreatedAt.UTC().Format(time.RFC3339), e.Kind, e.Environment, e.State,
			e.Customer, strconv.FormatInt(e.BaseMinor, 10), strconv.Itoa(e.RateBps), strconv.FormatInt(e.AmountMinor, 10),
			e.Currency, payout})
	}
	var b bytes.Buffer
	if err := csvexport.Write(&b, []string{"entry_id", "created_at_utc", "kind", "environment", "state", "customer",
		"base_minor", "rate_bps", "amount_minor", "currency", "payout_id"}, rows,
		map[int]bool{6: true, 7: true, 8: true}); err != nil {
		return err
	}
	c.raw = true
	h := c.W.Header()
	h.Set("Content-Type", "text/csv; charset=utf-8")
	h.Set("Content-Disposition", `attachment; filename="statement-`+from.Format("20060102")+`-`+to.AddDate(0, 0, -1).Format("20060102")+`.csv"`)
	c.W.WriteHeader(200)
	c.status = 200
	_, err = c.W.Write(b.Bytes())
	return err
}

func (s *Server) handleAdminStatement(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	if _, err := s.getReseller(c.Context(), c.Q, id); err != nil {
		return err
	}
	return s.statementCSV(c, id, true)
}

// ---- background step: PENDING entries whose hold period ended become ELIGIBLE ----

// PromoteEligible is run periodically by the API process (and directly by tests).
func (s *Server) PromoteEligible(ctx context.Context) (int, error) {
	n := 0
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		ids, err := collect(ctx, tx, `SELECT id FROM commission_entries WHERE state = 'PENDING' AND eligible_after <= $1
			ORDER BY id LIMIT 1000 FOR UPDATE SKIP LOCKED`, []any{s.now()}, func(r pgx.Rows) (string, error) {
			var id string
			return id, r.Scan(&id)
		})
		if err != nil {
			return err
		}
		for _, id := range ids {
			if _, err := tx.Exec(ctx, `UPDATE commission_entries SET state = 'ELIGIBLE', state_changed_at = now() WHERE id = $1`, id); err != nil {
				return err
			}
			if _, err := tx.Exec(ctx, `INSERT INTO commission_events (entry_id, from_state, to_state, actor_id, reason)
				VALUES ($1, 'PENDING', 'ELIGIBLE', NULL, 'hold period ended')`, id); err != nil {
				return err
			}
		}
		n = len(ids)
		return nil
	})
	return n, err
}

// Cleanup removes expired idempotency keys, sessions and invitations (not audit or financial data).
func (s *Server) Cleanup(ctx context.Context) error {
	now := s.now()
	for _, q := range []string{
		`DELETE FROM idempotency_keys WHERE created_at < $1 - interval '7 days'`,
		`DELETE FROM staff_sessions WHERE expires_at < $1 - interval '30 days'`,
		`DELETE FROM staff_invites WHERE expires_at < $1 - interval '30 days'`,
		`DELETE FROM customer_email_tokens WHERE expires_at < $1 - interval '30 days'`,
		`DELETE FROM customer_refresh_used u USING customer_sessions cs WHERE cs.id = u.session_id
			AND cs.expires_at < $1 - interval '30 days'`,
		`DELETE FROM customer_sessions cs WHERE cs.expires_at < $1 - interval '30 days'
			AND NOT EXISTS (SELECT 1 FROM customer_refresh_used u WHERE u.session_id = cs.id)`,
	} {
		if _, err := s.pool.Exec(ctx, q, now); err != nil {
			return err
		}
	}
	return nil
}
