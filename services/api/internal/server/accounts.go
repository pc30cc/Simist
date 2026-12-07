package server

import (
	"context"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/authz"
)

// ---- customer accounts ----

type accountView struct {
	ID          string       `json:"id"`
	Email       string       `json:"email"`
	Locale      string       `json:"locale"`
	Status      string       `json:"status"`
	CreatedVia  string       `json:"created_via"`
	CreatedAt   time.Time    `json:"created_at"`
	Entitled    bool         `json:"entitled"`
	Verified    bool         `json:"email_verified"`
	DeletionDue *time.Time   `json:"deletion_due_at"`
	Attribution *attribution `json:"attribution"`
}

type attribution struct {
	ResellerID   string    `json:"reseller_id"`
	ResellerName string    `json:"reseller_name"`
	Source       string    `json:"source"`
	AttributedAt time.Time `json:"attributed_at"`
	WindowEndsAt time.Time `json:"window_ends_at"`
}

const accountCols = `a.id, a.email, a.locale, a.status, a.created_via, a.created_at,
	EXISTS (SELECT 1 FROM entitlement_grants g WHERE g.account_id = a.id AND g.starts_at <= now()
		AND (g.ends_at IS NULL OR g.ends_at > now())
		AND NOT EXISTS (SELECT 1 FROM entitlement_revocations v WHERE v.grant_id = g.id)),
	a.email_verified_at IS NOT NULL, a.deletion_due_at,
	ra.reseller_id, r.display_name, ra.source, ra.attributed_at, ra.window_ends_at
	FROM customer_accounts a LEFT JOIN referral_attributions ra ON ra.account_id = a.id
	LEFT JOIN resellers r ON r.id = ra.reseller_id`

func scanAccount(r pgx.Rows) (accountView, error) {
	var v accountView
	var rid, rname, src *string
	var at, ends *time.Time
	err := r.Scan(&v.ID, &v.Email, &v.Locale, &v.Status, &v.CreatedVia, &v.CreatedAt, &v.Entitled, &v.Verified,
		&v.DeletionDue, &rid, &rname, &src, &at, &ends)
	if rid != nil {
		v.Attribution = &attribution{*rid, *rname, *src, *at, *ends}
	}
	return v, err
}

func (s *Server) getAccount(ctx context.Context, q querier, id string) (accountView, error) {
	items, err := collect(ctx, q, `SELECT `+accountCols+` WHERE a.id = $1`, []any{id}, scanAccount)
	if err != nil {
		return accountView{}, err
	}
	if len(items) == 0 {
		return accountView{}, errNotFound
	}
	return items[0], nil
}

func (s *Server) handleListAccounts(c *Ctx) error {
	p := c.page()
	where, args := "true", []any{}
	if p.Q != "" {
		args = append(args, likePattern(p.Q))
		where = `(lower(a.email) LIKE $1 OR a.id::text = $2)`
		args = append(args, strings.ToLower(p.Q))
	}
	if st := c.R.URL.Query().Get("status"); st != "" {
		args = append(args, st)
		where += " AND a.status = $" + itoa(len(args))
	}
	var total int
	if err := c.Q.QueryRow(c.Context(), `SELECT count(*) FROM customer_accounts a WHERE `+where, args...).Scan(&total); err != nil {
		return err
	}
	args = append(args, p.Limit, p.Offset)
	items, err := collect(c.Context(), c.Q, `SELECT `+accountCols+` WHERE `+where+` ORDER BY a.created_at DESC LIMIT $`+
		itoa(len(args)-1)+` OFFSET $`+itoa(len(args)), args, scanAccount)
	if err != nil {
		return err
	}
	return c.JSON(200, listResult[accountView]{items, total, p.Limit, p.Offset})
}

type createAccountReq struct {
	Email        string `json:"email"`
	Locale       string `json:"locale"`
	ReferralCode string `json:"referral_code"`
	Reason       string `json:"reason"`
}

// createAccount inserts a customer account and, with a referral code or a reseller, its first-touch attribution.
func (s *Server) createAccount(c *Ctx, email, locale, via string, resellerID *string, source string) (string, error) {
	email = strings.ToLower(strings.TrimSpace(email))
	if !validEmail(email) {
		return "", badRequest("email", "enter a valid email address")
	}
	if locale == "" {
		locale = "fa"
	}
	if locale != "fa" && locale != "en" {
		return "", badRequest("locale", "fa or en")
	}
	ctx := c.Context()
	var id string
	err := c.Tx.QueryRow(ctx, `INSERT INTO customer_accounts (email, locale, created_via, created_by) VALUES ($1,$2,$3,$4)
		ON CONFLICT DO NOTHING RETURNING id`, email, locale, via, c.User.ID).Scan(&id)
	if err == pgx.ErrNoRows {
		return "", conflict("an account with this email already exists")
	}
	if err != nil {
		return "", err
	}
	if resellerID != nil {
		st, err := s.settings(ctx, c.Tx)
		if err != nil {
			return "", err
		}
		now := s.now()
		if _, err := c.Tx.Exec(ctx, `INSERT INTO referral_attributions (account_id, reseller_id, source, consent_shown,
			attributed_at, window_ends_at, recorded_by) VALUES ($1,$2,$3,true,$4,$5,$6)`, id, *resellerID, source, now,
			now.AddDate(0, 0, st.AttributionWindowDays), c.User.ID); err != nil {
			return "", err
		}
	}
	return id, nil
}

func (s *Server) handleCreateAccount(c *Ctx) error {
	var in createAccountReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	var rid *string
	if code := strings.ToUpper(strings.TrimSpace(in.ReferralCode)); code != "" {
		var id string
		if err := c.Tx.QueryRow(c.Context(), `SELECT id FROM resellers WHERE referral_code = $1 AND status = 'ACTIVE'`, code).
			Scan(&id); err != nil {
			if err == pgx.ErrNoRows {
				return badRequest("referral_code", "no active reseller has this code")
			}
			return err
		}
		rid = &id
	}
	id, err := s.createAccount(c, in.Email, in.Locale, "admin", rid, "referral_code")
	if err != nil {
		return err
	}
	v, err := s.getAccount(c.Context(), c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit("account.create", "customer_account", id, in.Reason, nil, v); err != nil {
		return err
	}
	return c.JSON(201, v)
}

type accountDetail struct {
	accountView
	Entitlements []grantView    `json:"entitlements"`
	Purchases    []purchaseView `json:"purchases"`
	Pairs        []pairView     `json:"device_pairs"`
}

func (s *Server) handleGetAccount(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	ctx := c.Context()
	a, err := s.getAccount(ctx, c.Q, id)
	if err != nil {
		return err
	}
	d := accountDetail{accountView: a}
	if d.Entitlements, err = s.listGrants(ctx, c.Q, id); err != nil {
		return err
	}
	if authz.Allowed(c.User.Role, authz.PurchasesRecord) || authz.Allowed(c.User.Role, authz.AccountsRead) {
		if d.Purchases, err = s.listPurchases(ctx, c.Q, id); err != nil {
			return err
		}
	}
	if authz.Allowed(c.User.Role, authz.PairsRead) {
		if d.Pairs, err = s.listPairs(ctx, c.Q, "p.account_id = $1", id); err != nil {
			return err
		}
	} else {
		d.Pairs = []pairView{}
	}
	return c.JSON(200, d)
}

func (s *Server) handleAccountStatus(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		Status string `json:"status"`
		Reason string `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if in.Status != "ACTIVE" && in.Status != "DELETION_REQUESTED" {
		return badRequest("status", "ACTIVE or DELETION_REQUESTED (deletion itself follows the retention policy)")
	}
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `SELECT 1 FROM customer_accounts WHERE id = $1 FOR UPDATE`, id); err != nil {
		return err
	}
	before, err := s.getAccount(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	if before.Status == "DELETED" {
		return conflict("a deleted account cannot change")
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE customer_accounts SET status = $2, updated_at = now() WHERE id = $1`, id, in.Status); err != nil {
		return err
	}
	after, err := s.getAccount(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit("account.status", "customer_account", id, in.Reason, before, after); err != nil {
		return err
	}
	return c.JSON(200, after)
}

// ---- entitlements: append-only grants and revocations ----

type grantView struct {
	ID         string     `json:"id"`
	ProductID  *string    `json:"product_id"`
	ProductSKU *string    `json:"product_sku"`
	Source     string     `json:"source"`
	PurchaseID *string    `json:"purchase_id"`
	StartsAt   time.Time  `json:"starts_at"`
	EndsAt     *time.Time `json:"ends_at"`
	Reason     string     `json:"reason"`
	CreatedBy  string     `json:"created_by"`
	CreatedAt  time.Time  `json:"created_at"`
	RevokedAt  *time.Time `json:"revoked_at"`
	RevokeNote *string    `json:"revoke_reason"`
	Active     bool       `json:"active"`
}

func (s *Server) listGrants(ctx context.Context, q querier, accountID string) ([]grantView, error) {
	return collect(ctx, q, `SELECT g.id, g.product_id, p.sku, g.source, g.purchase_id, g.starts_at, g.ends_at, g.reason,
			coalesce(u.display_name, ''), g.created_at, v.revoked_at, v.reason,
			(v.grant_id IS NULL AND g.starts_at <= now() AND (g.ends_at IS NULL OR g.ends_at > now()))
		FROM entitlement_grants g LEFT JOIN products p ON p.id = g.product_id
		LEFT JOIN staff_users u ON u.id = g.created_by LEFT JOIN entitlement_revocations v ON v.grant_id = g.id
		WHERE g.account_id = $1 ORDER BY g.created_at DESC`, []any{accountID}, func(r pgx.Rows) (grantView, error) {
		var g grantView
		err := r.Scan(&g.ID, &g.ProductID, &g.ProductSKU, &g.Source, &g.PurchaseID, &g.StartsAt, &g.EndsAt, &g.Reason,
			&g.CreatedBy, &g.CreatedAt, &g.RevokedAt, &g.RevokeNote, &g.Active)
		return g, err
	})
}

type manualGrantReq struct {
	ProductID *string `json:"product_id"`
	Days      *int    `json:"days"` // nil = no end (super_admin only)
	Reason    string  `json:"reason"`
}

func (s *Server) handleManualGrant(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in manualGrantReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	unlimited := authz.Allowed(c.User.Role, authz.EntitlementsAdjustU)
	if in.Days == nil && !unlimited {
		return badRequest("days", "your role can grant at most 31 days")
	}
	if in.Days != nil {
		if *in.Days < 1 || *in.Days > 3660 {
			return badRequest("days", "1 to 3660 days")
		}
		if *in.Days > authz.SupportGrantLimitDays && !unlimited {
			return badRequest("days", "your role can grant at most 31 days")
		}
	}
	if in.ProductID != nil && !isUUID(*in.ProductID) {
		return badRequest("product_id", "invalid id")
	}
	ctx := c.Context()
	a, err := s.getAccount(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	if a.Status != "ACTIVE" {
		return conflict("only an active account can receive a grant")
	}
	now := s.now()
	var ends *time.Time
	if in.Days != nil {
		e := now.AddDate(0, 0, *in.Days)
		ends = &e
	}
	var gid string
	if err := c.Tx.QueryRow(ctx, `INSERT INTO entitlement_grants (account_id, product_id, source, starts_at, ends_at, reason,
		created_by) VALUES ($1,$2,'manual_adjustment',$3,$4,$5,$6) RETURNING id`, id, in.ProductID, now, ends, in.Reason,
		c.User.ID).Scan(&gid); err != nil {
		return err
	}
	after := map[string]any{"grant_id": gid, "product_id": in.ProductID, "starts_at": now, "ends_at": ends}
	if err := c.Audit("entitlement.manual_grant", "customer_account", id, in.Reason, nil, after); err != nil {
		return err
	}
	grants, err := s.listGrants(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	return c.JSON(201, map[string]any{"grant_id": gid, "entitlements": grants})
}

func (s *Server) handleRevokeGrant(c *Ctx) error {
	gid, err := c.pathID("grant_id")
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
	ctx := c.Context()
	var accountID, source string
	if err := c.Tx.QueryRow(ctx, `SELECT account_id, source FROM entitlement_grants WHERE id = $1`, gid).Scan(&accountID, &source); err != nil {
		return err
	}
	// Only time that nobody paid for can be revoked here. A purchase ends through a recorded refund (finance); time
	// bought with the wallet or a reseller's code is paid too: finance credits the wallet and records why.
	if source != "manual_adjustment" && source != "gift" {
		return conflict("a paid entitlement ends through a recorded refund or wallet credit, not a manual revocation")
	}
	tag, err := c.Tx.Exec(ctx, `INSERT INTO entitlement_revocations (grant_id, reason, revoked_by) VALUES ($1,$2,$3)
		ON CONFLICT DO NOTHING`, gid, in.Reason, c.User.ID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return conflict("this grant is already revoked")
	}
	if err := c.Audit("entitlement.revoke", "entitlement_grant", gid, in.Reason, map[string]any{"revoked": false},
		map[string]any{"revoked": true, "account_id": accountID}); err != nil {
		return err
	}
	grants, err := s.listGrants(ctx, c.Tx, accountID)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"entitlements": grants})
}

// ---- device pairs: sanitized compatibility facts; a release frees the licence seat only ----

type pairView struct {
	ID                  string     `json:"id"`
	AccountID           string     `json:"account_id"`
	GatewayOS           string     `json:"gateway_os"`
	GatewayAppVersion   string     `json:"gateway_app_version"`
	CompanionOS         string     `json:"companion_os"`
	CompanionAppVersion string     `json:"companion_app_version"`
	Compatibility       string     `json:"compatibility"`
	AssignedAt          time.Time  `json:"assigned_at"`
	ReleasedAt          *time.Time `json:"released_at"`
	ReleaseReason       *string    `json:"release_reason"`
}

func (s *Server) listPairs(ctx context.Context, q querier, where string, args ...any) ([]pairView, error) {
	return collect(ctx, q, `SELECT p.id, p.account_id, p.gateway_os, p.gateway_app_version, p.companion_os,
		p.companion_app_version, p.compatibility, p.assigned_at, p.released_at, p.release_reason
		FROM device_pairs p WHERE `+where+` ORDER BY p.assigned_at DESC LIMIT 200`, args, func(r pgx.Rows) (pairView, error) {
		var p pairView
		err := r.Scan(&p.ID, &p.AccountID, &p.GatewayOS, &p.GatewayAppVersion, &p.CompanionOS, &p.CompanionAppVersion,
			&p.Compatibility, &p.AssignedAt, &p.ReleasedAt, &p.ReleaseReason)
		return p, err
	})
}

func (s *Server) handleListPairs(c *Ctx) error {
	v := c.R.URL.Query()
	where, args := "true", []any{}
	if cpt := v.Get("compatibility"); cpt != "" {
		args = append(args, cpt)
		where = "p.compatibility = $1"
	}
	items, err := s.listPairs(c.Context(), c.Q, where, args...)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items})
}

// handleReleasePair records that a licence seat was released. It cannot reach the phones: unpairing is a local
// action on the phones and no server message can end, open or authenticate a local session (ADR-0012).
func (s *Server) handleReleasePair(c *Ctx) error {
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
	ctx := c.Context()
	tag, err := c.Tx.Exec(ctx, `UPDATE device_pairs SET released_at = now(), released_by = $2, release_reason = $3
		WHERE id = $1 AND released_at IS NULL`, id, c.User.ID, in.Reason)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return conflict("no assigned pair with this id")
	}
	items, err := s.listPairs(ctx, c.Tx, "p.id = $1", id)
	if err != nil {
		return err
	}
	if err := c.Audit("pair.release_seat", "device_pair", id, in.Reason, map[string]any{"released": false},
		map[string]any{"released": true}); err != nil {
		return err
	}
	return c.JSON(200, items[0])
}

func trimmedLen(s string) int { return utf8.RuneCountInString(strings.TrimSpace(s)) }
