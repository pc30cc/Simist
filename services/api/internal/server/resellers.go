package server

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

type resellerView struct {
	ID                string    `json:"id"`
	LegalName         string    `json:"legal_name"`
	DisplayName       string    `json:"display_name"`
	City              string    `json:"city"`
	ContactEmail      string    `json:"contact_email"`
	Status            string    `json:"status"`
	ReferralCode      string    `json:"referral_code"`
	CommissionRateBps *int      `json:"commission_rate_bps"`
	Notes             string    `json:"notes"`
	CreatedAt         time.Time `json:"created_at"`
	AttributedCount   int       `json:"attributed_accounts"`
}

const resellerCols = `r.id, r.legal_name, r.display_name, r.city, r.contact_email, r.status, r.referral_code,
	r.commission_rate_bps, r.notes, r.created_at,
	(SELECT count(*) FROM referral_attributions ra WHERE ra.reseller_id = r.id) FROM resellers r`

func scanReseller(r pgx.Rows) (resellerView, error) {
	var v resellerView
	err := r.Scan(&v.ID, &v.LegalName, &v.DisplayName, &v.City, &v.ContactEmail, &v.Status, &v.ReferralCode,
		&v.CommissionRateBps, &v.Notes, &v.CreatedAt, &v.AttributedCount)
	return v, err
}

func (s *Server) getReseller(ctx context.Context, q querier, id string) (resellerView, error) {
	items, err := collect(ctx, q, `SELECT `+resellerCols+` WHERE r.id = $1`, []any{id}, scanReseller)
	if err != nil {
		return resellerView{}, err
	}
	if len(items) == 0 {
		return resellerView{}, errNotFound
	}
	return items[0], nil
}

func (s *Server) handleListResellers(c *Ctx) error {
	p := c.page()
	where, args := "true", []any{}
	if p.Q != "" {
		args = append(args, likePattern(p.Q))
		where = `(lower(r.display_name) LIKE $1 OR lower(r.legal_name) LIKE $1 OR lower(r.referral_code) LIKE $1 OR lower(r.city) LIKE $1)`
	}
	if st := c.R.URL.Query().Get("status"); st != "" {
		args = append(args, st)
		where += " AND r.status = $" + itoa(len(args))
	}
	var total int
	if err := c.Q.QueryRow(c.Context(), `SELECT count(*) FROM resellers r WHERE `+where, args...).Scan(&total); err != nil {
		return err
	}
	args = append(args, p.Limit, p.Offset)
	items, err := collect(c.Context(), c.Q, `SELECT `+resellerCols+` WHERE `+where+` ORDER BY r.created_at DESC LIMIT $`+
		itoa(len(args)-1)+` OFFSET $`+itoa(len(args)), args, scanReseller)
	if err != nil {
		return err
	}
	return c.JSON(200, listResult[resellerView]{items, total, p.Limit, p.Offset})
}

// newReferralCode: 8 characters from an alphabet without look-alikes (no 0/O, 1/I/L).
func newReferralCode() string {
	const alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
	b := make([]byte, 8)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	for i := range b {
		b[i] = alphabet[int(b[i])%len(alphabet)]
	}
	return string(b)
}

type resellerFields struct {
	LegalName         *string         `json:"legal_name"`
	DisplayName       *string         `json:"display_name"`
	City              *string         `json:"city"`
	ContactEmail      *string         `json:"contact_email"`
	CommissionRateBps json.RawMessage `json:"commission_rate_bps"`
	Notes             *string         `json:"notes"`
}

func (f resellerFields) validate() (map[string]any, error) {
	out := map[string]any{}
	str := func(name string, v *string, min, max int) error {
		if v == nil {
			return nil
		}
		t := strings.TrimSpace(*v)
		if n := utf8.RuneCountInString(t); n < min || n > max {
			return badRequest(name, "length out of range")
		}
		out[name] = t
		return nil
	}
	if err := str("legal_name", f.LegalName, 2, 200); err != nil {
		return nil, err
	}
	if err := str("display_name", f.DisplayName, 2, 120); err != nil {
		return nil, err
	}
	if err := str("city", f.City, 0, 80); err != nil {
		return nil, err
	}
	if err := str("notes", f.Notes, 0, 2000); err != nil {
		return nil, err
	}
	if f.ContactEmail != nil {
		e := strings.ToLower(strings.TrimSpace(*f.ContactEmail))
		if e != "" && !validEmail(e) {
			return nil, badRequest("contact_email", "enter a valid email address or leave it empty")
		}
		out["contact_email"] = e
	}
	if f.CommissionRateBps != nil {
		var v *int
		if err := json.Unmarshal(f.CommissionRateBps, &v); err != nil || (v != nil && (*v < 0 || *v > 10000)) {
			return nil, badRequest("commission_rate_bps", "basis points 0..10000, or null to use the global setting")
		}
		out["commission_rate_bps"] = v
	}
	return out, nil
}

type createResellerReq struct {
	resellerFields
	Owner struct {
		Email       string `json:"email"`
		DisplayName string `json:"display_name"`
	} `json:"owner"`
	Reason string `json:"reason"`
}

func (s *Server) handleCreateReseller(c *Ctx) error {
	var in createResellerReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if in.LegalName == nil || in.DisplayName == nil {
		return badRequest("display_name", "legal and display names are required")
	}
	f, err := in.validate()
	if err != nil {
		return err
	}
	ctx := c.Context()
	var id string
	for attempt := 0; ; attempt++ {
		err = c.Tx.QueryRow(ctx, `INSERT INTO resellers (legal_name, display_name, city, contact_email, commission_rate_bps,
			notes, referral_code) VALUES ($1,$2,coalesce($3,''),coalesce($4,''),$5,coalesce($6,''),$7)
			ON CONFLICT (referral_code) DO NOTHING RETURNING id`, f["legal_name"], f["display_name"], f["city"],
			f["contact_email"], f["commission_rate_bps"], f["notes"], newReferralCode()).Scan(&id)
		if err == pgx.ErrNoRows && attempt < 5 {
			continue
		}
		if err != nil {
			return err
		}
		break
	}
	owner, link, exp, err := s.createStaffUser(c, createStaffReq{Email: in.Owner.Email, DisplayName: in.Owner.DisplayName,
		Role: "reseller_owner", ResellerID: &id, Reason: in.Reason})
	if err != nil {
		if ae, ok := err.(*APIError); ok && ae.Field != "" {
			ae.Field = "owner." + ae.Field
		}
		return err
	}
	v, err := s.getReseller(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit("reseller.create", "reseller", id, in.Reason, nil, v); err != nil {
		return err
	}
	return c.JSON(201, map[string]any{"reseller": v, "owner": owner, "invite_url": link, "invite_expires_at": exp})
}

type resellerDetail struct {
	resellerView
	Staff    []staffView   `json:"staff"`
	Balances []balanceView `json:"balances"`
	Payouts  []payoutView  `json:"payouts"`
}

func (s *Server) handleGetReseller(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	ctx := c.Context()
	v, err := s.getReseller(ctx, c.Q, id)
	if err != nil {
		return err
	}
	d := resellerDetail{resellerView: v}
	if d.Staff, err = collect(ctx, c.Q, `SELECT `+staffCols+` WHERE u.reseller_id = $1 ORDER BY u.created_at`, []any{id}, scanStaff); err != nil {
		return err
	}
	if d.Balances, err = s.balances(ctx, c.Q, id); err != nil {
		return err
	}
	if d.Payouts, err = s.listPayouts(ctx, c.Q, "p.reseller_id = $1", id); err != nil {
		return err
	}
	return c.JSON(200, d)
}

type patchResellerReq struct {
	resellerFields
	Status *string `json:"status"`
	Reason string  `json:"reason"`
}

func (s *Server) handlePatchReseller(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in patchResellerReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	f, err := in.validate()
	if err != nil {
		return err
	}
	if in.Status != nil {
		switch *in.Status {
		case "ACTIVE", "SUSPENDED", "CLOSED":
			f["status"] = *in.Status
		default:
			return badRequest("status", "ACTIVE, SUSPENDED or CLOSED")
		}
	}
	if len(f) == 0 {
		return badRequest("", "nothing to change")
	}
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `SELECT 1 FROM resellers WHERE id = $1 FOR UPDATE`, id); err != nil {
		return err
	}
	before, err := s.getReseller(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	if before.Status == "CLOSED" {
		return conflict("a closed reseller cannot change")
	}
	cols := map[string]string{"legal_name": "legal_name", "display_name": "display_name", "city": "city",
		"contact_email": "contact_email", "commission_rate_bps": "commission_rate_bps", "notes": "notes", "status": "status"}
	for k, v := range f {
		if _, err := c.Tx.Exec(ctx, `UPDATE resellers SET `+cols[k]+` = $2, updated_at = now() WHERE id = $1`, id, v); err != nil {
			return err
		}
	}
	if st, ok := f["status"]; ok && st != "ACTIVE" {
		if _, err := c.Tx.Exec(ctx, `UPDATE staff_sessions SET revoked_at = now() WHERE revoked_at IS NULL AND user_id IN
			(SELECT id FROM staff_users WHERE reseller_id = $1)`, id); err != nil {
			return err
		}
	}
	after, err := s.getReseller(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit("reseller.update", "reseller", id, in.Reason, before, after); err != nil {
		return err
	}
	return c.JSON(200, after)
}

// handleRotateReferralCode issues a new code; links with the old code stop working. Existing attributions stay.
func (s *Server) handleRotateReferralCode(c *Ctx) error {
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
	before, err := s.getReseller(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE resellers SET referral_code = $2, updated_at = now() WHERE id = $1`, id,
		newReferralCode()); err != nil {
		return err
	}
	after, err := s.getReseller(ctx, c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit("reseller.referral_code_rotated", "reseller", id, in.Reason,
		map[string]string{"referral_code": before.ReferralCode}, map[string]string{"referral_code": after.ReferralCode}); err != nil {
		return err
	}
	return c.JSON(200, after)
}

func (s *Server) handleCreateResellerStaff(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in createStaffReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	// One panel user per reseller (prepaid model): a new owner only when the previous one is disabled.
	if in.Role != "reseller_owner" {
		return badRequest("role", "reseller_owner")
	}
	var users int
	if err := c.Tx.QueryRow(c.Context(), `SELECT count(*) FROM staff_users WHERE reseller_id = $1 AND status <> 'DISABLED'`,
		id).Scan(&users); err != nil {
		return err
	}
	if users > 0 {
		return conflict("this reseller already has its panel user; disable it first to invite another")
	}
	r, err := s.getReseller(c.Context(), c.Tx, id)
	if err != nil {
		return err
	}
	if r.Status == "CLOSED" {
		return conflict("a closed reseller cannot get new users")
	}
	in.ResellerID = &id
	v, link, exp, err := s.createStaffUser(c, in)
	if err != nil {
		return err
	}
	return c.JSON(201, map[string]any{"user": v, "invite_url": link, "invite_expires_at": exp})
}

// ---- public referral page data (transparent: shows who referred and for how long) ----

func (s *Server) handlePublicReferral(c *Ctx) error {
	if !s.limiter.allow("referral-ip:"+c.IPKey, 30, 30, s.now()) {
		return errRateLimited
	}
	code := strings.ToUpper(c.R.PathValue("code"))
	if len(code) < 4 || len(code) > 16 {
		return errNotFound
	}
	var name, city string
	if err := c.Q.QueryRow(c.Context(), `SELECT display_name, city FROM resellers WHERE referral_code = $1 AND status = 'ACTIVE'`,
		code).Scan(&name, &city); err != nil {
		if err == pgx.ErrNoRows {
			return errNotFound
		}
		return err
	}
	st, err := s.settings(c.Context(), c.Q)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"code": code, "reseller_name": name, "city": city,
		"attribution_window_days": st.AttributionWindowDays, "branding": st.Branding})
}
