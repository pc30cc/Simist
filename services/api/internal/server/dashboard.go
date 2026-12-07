package server

import (
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/audit"
	"github.com/pc30cc/simist/services/api/internal/authz"
)

// handleDashboard returns only the figures the caller's role may read.
func (s *Server) handleDashboard(c *Ctx) error {
	ctx := c.Context()
	role := c.User.Role
	out := map[string]any{}
	count := func(key, sql string) error {
		var n int64
		if err := c.Q.QueryRow(ctx, sql).Scan(&n); err != nil {
			return err
		}
		out[key] = n
		return nil
	}
	if authz.Allowed(role, authz.AccountsRead) {
		if err := count("accounts", `SELECT count(*) FROM customer_accounts WHERE status <> 'DELETED'`); err != nil {
			return err
		}
		if err := count("accounts_new_7d", `SELECT count(*) FROM customer_accounts WHERE created_at > now() - interval '7 days'`); err != nil {
			return err
		}
		if err := count("entitled_accounts", `SELECT count(DISTINCT g.account_id) FROM entitlement_grants g
			WHERE g.starts_at <= now() AND (g.ends_at IS NULL OR g.ends_at > now())
			AND NOT EXISTS (SELECT 1 FROM entitlement_revocations v WHERE v.grant_id = g.id)`); err != nil {
			return err
		}
	}
	if authz.Allowed(role, authz.PairsRead) {
		if err := count("assigned_pairs", `SELECT count(*) FROM device_pairs WHERE released_at IS NULL`); err != nil {
			return err
		}
	}
	if authz.Allowed(role, authz.SupportRead) {
		if err := count("open_cases", `SELECT count(*) FROM support_cases WHERE status IN ('OPEN', 'WAITING')`); err != nil {
			return err
		}
	}
	if authz.Allowed(role, authz.ResellersRead) {
		if err := count("active_resellers", `SELECT count(*) FROM resellers WHERE status = 'ACTIVE'`); err != nil {
			return err
		}
		if err := count("open_payouts", `SELECT count(*) FROM payout_requests WHERE status IN ('REQUESTED', 'APPROVED')`); err != nil {
			return err
		}
		if err := count("eligible_commissions", `SELECT count(*) FROM commission_entries WHERE state = 'ELIGIBLE'`); err != nil {
			return err
		}
	}
	if authz.Allowed(role, authz.PurchasesRecord) {
		sales, err := collect(ctx, c.Q, `SELECT environment, currency, count(*), sum(amount_minor) FROM purchases
			WHERE occurred_at > now() - interval '30 days' GROUP BY 1, 2 ORDER BY 1, 2`, nil, func(r pgx.Rows) (map[string]any, error) {
			var env, cur string
			var n, sum int64
			err := r.Scan(&env, &cur, &n, &sum)
			return map[string]any{"environment": env, "currency": cur, "count": n, "amount_minor": sum}, err
		})
		if err != nil {
			return err
		}
		out["sales_30d"] = sales
	}
	if authz.Allowed(role, authz.ReleasesRead) {
		if err := count("draft_releases", `SELECT count(*) FROM releases WHERE status IN ('DRAFT', 'APPROVED')`); err != nil {
			return err
		}
	}
	st, err := s.settings(ctx, c.Q)
	if err != nil {
		return err
	}
	series := func(key, sql string, args ...any) error {
		pts, err := collect(ctx, c.Q, sql, args, func(r pgx.Rows) (map[string]any, error) {
			var day time.Time
			var v int64
			err := r.Scan(&day, &v)
			return map[string]any{"day": day.Format("2006-01-02"), "value": v}, err
		})
		if err == nil {
			out[key] = pts
		}
		return err
	}
	const days = `SELECT d::date, %s FROM generate_series(current_date - 29, current_date, interval '1 day') d `
	if authz.Allowed(role, authz.AccountsRead) {
		if err := series("accounts_daily", fmt.Sprintf(days, `(SELECT count(*) FROM customer_accounts a
			WHERE a.created_at >= d AND a.created_at < d + interval '1 day')`)+"ORDER BY 1"); err != nil {
			return err
		}
	}
	if authz.Allowed(role, authz.PurchasesRecord) {
		if err := series("sales_daily", fmt.Sprintf(days, `(SELECT coalesce(sum(p.amount_minor), 0) FROM purchases p
			WHERE p.environment = 'production' AND p.currency = $1 AND p.occurred_at >= d
			AND p.occurred_at < d + interval '1 day')`)+"ORDER BY 1", st.DefaultCurrency); err != nil {
			return err
		}
		out["sales_currency"] = st.DefaultCurrency
	}
	out["commission_terms_set"] = st.CommissionRateBps != nil && st.CommissionBase != ""
	out["payment_provider_connected"] = false
	return c.JSON(200, out)
}

type auditView struct {
	ID         int64     `json:"id"`
	At         time.Time `json:"at"`
	ActorID    *string   `json:"actor_id"`
	ActorName  *string   `json:"actor_name"`
	ActorRole  string    `json:"actor_role"`
	Action     string    `json:"action"`
	TargetType string    `json:"target_type"`
	TargetID   string    `json:"target_id"`
	Reason     string    `json:"reason"`
	Before     any       `json:"before"`
	After      any       `json:"after"`
	RequestID  string    `json:"request_id"`
	IP         string    `json:"ip"`
}

func (s *Server) handleListAudit(c *Ctx) error {
	p := c.page()
	v := c.R.URL.Query()
	where, args := "true", []any{}
	add := func(cond string, val any) {
		args = append(args, val)
		where += " AND " + cond + itoa(len(args))
	}
	if t := v.Get("target_type"); t != "" {
		add("e.target_type = $", t)
	}
	if t := v.Get("target_id"); t != "" {
		add("e.target_id = $", t)
	}
	if a := v.Get("actor_id"); a != "" {
		if !isUUID(a) {
			return badRequest("actor_id", "invalid id")
		}
		add("e.actor_id = $", a)
	}
	if a := v.Get("action"); a != "" {
		add("e.action LIKE $", a+"%")
	}
	var total int
	if err := c.Q.QueryRow(c.Context(), `SELECT count(*) FROM audit_events e WHERE `+where, args...).Scan(&total); err != nil {
		return err
	}
	args = append(args, p.Limit, p.Offset)
	items, err := collect(c.Context(), c.Q, `SELECT e.id, e.at, e.actor_id, u.display_name, e.actor_role, e.action,
		e.target_type, e.target_id, e.reason, e.before, e.after, e.request_id, e.ip
		FROM audit_events e LEFT JOIN staff_users u ON u.id = e.actor_id WHERE `+where+` ORDER BY e.id DESC LIMIT $`+
		itoa(len(args)-1)+` OFFSET $`+itoa(len(args)), args, func(r pgx.Rows) (auditView, error) {
		var a auditView
		return a, r.Scan(&a.ID, &a.At, &a.ActorID, &a.ActorName, &a.ActorRole, &a.Action, &a.TargetType, &a.TargetID,
			&a.Reason, &a.Before, &a.After, &a.RequestID, &a.IP)
	})
	if err != nil {
		return err
	}
	return c.JSON(200, listResult[auditView]{items, total, p.Limit, p.Offset})
}

func (s *Server) handleVerifyAudit(c *Ctx) error {
	res, err := audit.Verify(c.Context(), c.Q)
	if err != nil {
		return err
	}
	return c.JSON(200, res)
}

func (s *Server) handleLive(c *Ctx) error { return c.JSON(200, map[string]string{"status": "live"}) }

func (s *Server) handleReady(c *Ctx) error {
	var one int
	if err := c.Q.QueryRow(c.Context(), `SELECT 1`).Scan(&one); err != nil {
		return &APIError{Status: 503, Code: "not_ready", Message: "database unavailable"}
	}
	return c.JSON(200, map[string]string{"status": "ready"})
}
