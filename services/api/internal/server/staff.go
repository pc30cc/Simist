package server

import (
	"net/mail"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/authz"
	"github.com/pc30cc/simist/services/api/internal/security"
)

type staffView struct {
	ID          string     `json:"id"`
	Email       string     `json:"email"`
	DisplayName string     `json:"display_name"`
	Role        string     `json:"role"`
	ResellerID  *string    `json:"reseller_id"`
	Reseller    *string    `json:"reseller_name"`
	Status      string     `json:"status"`
	MFAEnabled  bool       `json:"mfa_enabled"`
	LockedUntil *time.Time `json:"locked_until"`
	LastLoginAt *time.Time `json:"last_login_at"`
	CreatedAt   time.Time  `json:"created_at"`
}

const staffCols = `u.id, u.email, u.display_name, u.role, u.reseller_id, r.display_name, u.status, u.totp_enabled,
	u.locked_until, u.last_login_at, u.created_at FROM staff_users u LEFT JOIN resellers r ON r.id = u.reseller_id`

func scanStaff(r pgx.Rows) (staffView, error) {
	var v staffView
	err := r.Scan(&v.ID, &v.Email, &v.DisplayName, &v.Role, &v.ResellerID, &v.Reseller, &v.Status, &v.MFAEnabled,
		&v.LockedUntil, &v.LastLoginAt, &v.CreatedAt)
	return v, err
}

func (s *Server) getStaff(c *Ctx, q querier, id string) (staffView, error) {
	items, err := collect(c.Context(), q, `SELECT `+staffCols+` WHERE u.id = $1`, []any{id}, scanStaff)
	if err != nil {
		return staffView{}, err
	}
	if len(items) == 0 {
		return staffView{}, errNotFound
	}
	return items[0], nil
}

func (s *Server) handleListStaff(c *Ctx) error {
	p := c.page()
	v := c.R.URL.Query()
	where, args := []string{"true"}, []any{}
	if p.Q != "" {
		args = append(args, likePattern(p.Q))
		where = append(where, `(lower(u.email) LIKE $1 OR lower(u.display_name) LIKE $1)`)
	}
	if r := v.Get("role"); r != "" {
		args = append(args, r)
		where = append(where, "u.role = $"+itoa(len(args)))
	}
	if rid := v.Get("reseller_id"); rid != "" {
		if !isUUID(rid) {
			return badRequest("reseller_id", "invalid id")
		}
		args = append(args, rid)
		where = append(where, "u.reseller_id = $"+itoa(len(args)))
	}
	w := strings.Join(where, " AND ")
	var total int
	if err := c.Q.QueryRow(c.Context(), `SELECT count(*) FROM staff_users u WHERE `+w, args...).Scan(&total); err != nil {
		return err
	}
	args = append(args, p.Limit, p.Offset)
	items, err := collect(c.Context(), c.Q, `SELECT `+staffCols+` WHERE `+w+` ORDER BY u.created_at DESC LIMIT $`+
		itoa(len(args)-1)+` OFFSET $`+itoa(len(args)), args, scanStaff)
	if err != nil {
		return err
	}
	return c.JSON(200, listResult[staffView]{items, total, p.Limit, p.Offset})
}

func validEmail(e string) bool {
	a, err := mail.ParseAddress(e)
	return err == nil && a.Address == e && len(e) <= 254
}

type createStaffReq struct {
	Email       string  `json:"email"`
	DisplayName string  `json:"display_name"`
	Role        string  `json:"role"`
	ResellerID  *string `json:"reseller_id"`
	Reason      string  `json:"reason"`
}

// issueInvite stores a single-use token and returns a link. The token travels in the URL fragment, which browsers
// never send to a server, so it does not reach proxy or access logs.
func (s *Server) issueInvite(c *Ctx, userID string) (string, time.Time, error) {
	tok := security.RandomToken(32)
	exp := s.now().Add(inviteValidFor)
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_invites SET used_at = now() WHERE user_id = $1 AND used_at IS NULL`, userID); err != nil {
		return "", exp, err
	}
	if _, err := c.Tx.Exec(ctx, `INSERT INTO staff_invites (token_hash, user_id, created_by, expires_at) VALUES ($1,$2,$3,$4)`,
		security.HashToken(tok), userID, c.User.ID, exp); err != nil {
		return "", exp, err
	}
	b, err := s.branding(ctx, c.Tx)
	if err != nil {
		return "", exp, err
	}
	return "https://" + b.PublicDomain + "/invite#t=" + tok, exp, nil
}

// createStaffUser is shared by the staff screen and by reseller creation (the shop's first owner).
func (s *Server) createStaffUser(c *Ctx, in createStaffReq) (staffView, string, time.Time, error) {
	email := strings.ToLower(strings.TrimSpace(in.Email))
	name := strings.TrimSpace(in.DisplayName)
	role := authz.Role(in.Role)
	switch {
	case !validEmail(email):
		return staffView{}, "", time.Time{}, badRequest("email", "enter a valid email address")
	case utf8.RuneCountInString(name) < 1 || utf8.RuneCountInString(name) > 120:
		return staffView{}, "", time.Time{}, badRequest("display_name", "1 to 120 characters")
	case !role.Valid():
		return staffView{}, "", time.Time{}, badRequest("role", "unknown role")
	case role.IsReseller() != (in.ResellerID != nil):
		return staffView{}, "", time.Time{}, badRequest("reseller_id", "reseller roles need a reseller; other roles must not have one")
	}
	var id string
	err := c.Tx.QueryRow(c.Context(), `INSERT INTO staff_users (email, display_name, role, reseller_id) VALUES ($1,$2,$3,$4)
		RETURNING id`, email, name, string(role), in.ResellerID).Scan(&id)
	if err != nil {
		if ae := mapDBError(err); ae != nil && ae.Code == "conflict" {
			return staffView{}, "", time.Time{}, conflict("a user with this email already exists")
		}
		return staffView{}, "", time.Time{}, err
	}
	link, exp, err := s.issueInvite(c, id)
	if err != nil {
		return staffView{}, "", exp, err
	}
	v, err := s.getStaff(c, c.Tx, id)
	if err != nil {
		return v, "", exp, err
	}
	if err := c.Audit("staff.create", "staff_user", id, in.Reason, nil, v); err != nil {
		return v, "", exp, err
	}
	return v, link, exp, nil
}

func (s *Server) handleCreateStaff(c *Ctx) error {
	var in createStaffReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if in.ResellerID != nil && !isUUID(*in.ResellerID) {
		return badRequest("reseller_id", "invalid id")
	}
	v, link, exp, err := s.createStaffUser(c, in)
	if err != nil {
		return err
	}
	return c.JSON(201, map[string]any{"user": v, "invite_url": link, "invite_expires_at": exp})
}

func (s *Server) handleGetStaff(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	v, err := s.getStaff(c, c.Q, id)
	if err != nil {
		return err
	}
	return c.JSON(200, v)
}

type patchStaffReq struct {
	DisplayName *string `json:"display_name"`
	Role        *string `json:"role"`
	Status      *string `json:"status"`
	Reason      string  `json:"reason"`
}

// activeSuperAdmins counts the super_admins that can still sign in, so the last one cannot be demoted or disabled.
func activeSuperAdmins(c *Ctx) (int, error) {
	var n int
	err := c.Tx.QueryRow(c.Context(), `SELECT count(*) FROM staff_users WHERE role = 'super_admin' AND status = 'ACTIVE'`).Scan(&n)
	return n, err
}

func (s *Server) handlePatchStaff(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in patchStaffReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `SELECT 1 FROM staff_users WHERE id = $1 FOR UPDATE`, id); err != nil {
		return err
	}
	before, err := s.getStaff(c, c.Tx, id)
	if err != nil {
		return err
	}
	if id == c.User.ID && (in.Role != nil || in.Status != nil) {
		return badRequest("", "you cannot change your own role or status")
	}
	if in.DisplayName != nil {
		n := strings.TrimSpace(*in.DisplayName)
		if utf8.RuneCountInString(n) < 1 || utf8.RuneCountInString(n) > 120 {
			return badRequest("display_name", "1 to 120 characters")
		}
		if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET display_name = $2, updated_at = now() WHERE id = $1`, id, n); err != nil {
			return err
		}
	}
	if in.Role != nil {
		r := authz.Role(*in.Role)
		if !r.Valid() || r.IsReseller() != authz.Role(before.Role).IsReseller() {
			return badRequest("role", "unknown role, or a change between administrative and reseller roles (create a new user instead)")
		}
		if before.Role == "super_admin" && r != authz.SuperAdmin {
			if n, err := activeSuperAdmins(c); err != nil || n <= 1 {
				return conflict("the last active super_admin cannot be demoted")
			}
		}
		if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET role = $2, updated_at = now() WHERE id = $1`, id, string(r)); err != nil {
			return err
		}
	}
	if in.Status != nil {
		st := *in.Status
		if st != "ACTIVE" && st != "DISABLED" {
			return badRequest("status", "ACTIVE or DISABLED")
		}
		if st == "ACTIVE" && before.Status == "INVITED" {
			return badRequest("status", "an invited user becomes active by accepting the invitation")
		}
		if st == "DISABLED" && before.Role == "super_admin" {
			if n, err := activeSuperAdmins(c); err != nil || n <= 1 {
				return conflict("the last active super_admin cannot be disabled")
			}
		}
		if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET status = $2, updated_at = now() WHERE id = $1`, id, st); err != nil {
			return err
		}
	}
	// Any change of role or status ends the user's sessions so the new rights apply at once.
	if in.Role != nil || in.Status != nil {
		if _, err := c.Tx.Exec(ctx, `UPDATE staff_sessions SET revoked_at = now() WHERE user_id = $1 AND revoked_at IS NULL`, id); err != nil {
			return err
		}
	}
	after, err := s.getStaff(c, c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit("staff.update", "staff_user", id, in.Reason, before, after); err != nil {
		return err
	}
	return c.JSON(200, after)
}

type reasonReq struct {
	Reason string `json:"reason"`
}

func (s *Server) staffAction(c *Ctx, action string, apply func(id string) (map[string]any, error)) error {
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
	if _, err := c.Tx.Exec(c.Context(), `SELECT 1 FROM staff_users WHERE id = $1 FOR UPDATE`, id); err != nil {
		return err
	}
	before, err := s.getStaff(c, c.Tx, id)
	if err != nil {
		return err
	}
	out, err := apply(id)
	if err != nil {
		return err
	}
	after, err := s.getStaff(c, c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit(action, "staff_user", id, in.Reason, before, after); err != nil {
		return err
	}
	if out == nil {
		out = map[string]any{}
	}
	out["user"] = after
	return c.JSON(200, out)
}

// handleResetAccess issues a new single-use link to set a password, and ends the user's sessions. The old password
// stops working only when the link is used; a super_admin can also disable the user.
func (s *Server) handleResetAccess(c *Ctx) error {
	return s.staffAction(c, "staff.access_link", func(id string) (map[string]any, error) {
		if _, err := c.Tx.Exec(c.Context(), `UPDATE staff_sessions SET revoked_at = now() WHERE user_id = $1 AND revoked_at IS NULL`, id); err != nil {
			return nil, err
		}
		link, exp, err := s.issueInvite(c, id)
		return map[string]any{"invite_url": link, "invite_expires_at": exp}, err
	})
}

func (s *Server) handleResetMFA(c *Ctx) error {
	return s.staffAction(c, "staff.mfa_reset", func(id string) (map[string]any, error) {
		if id == c.User.ID {
			return nil, badRequest("", "another super_admin must reset your two-step verification")
		}
		ctx := c.Context()
		if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET totp_enabled = false, totp_secret_enc = NULL, totp_last_step = 0,
			updated_at = now() WHERE id = $1`, id); err != nil {
			return nil, err
		}
		if _, err := c.Tx.Exec(ctx, `DELETE FROM staff_recovery_codes WHERE user_id = $1`, id); err != nil {
			return nil, err
		}
		_, err := c.Tx.Exec(ctx, `UPDATE staff_sessions SET revoked_at = now() WHERE user_id = $1 AND revoked_at IS NULL`, id)
		return nil, err
	})
}

func (s *Server) handleUnlockStaff(c *Ctx) error {
	return s.staffAction(c, "staff.unlock", func(id string) (map[string]any, error) {
		_, err := c.Tx.Exec(c.Context(), `UPDATE staff_users SET locked_until = NULL, failed_logins = 0 WHERE id = $1`, id)
		return nil, err
	})
}

func itoa(n int) string { return strconv.Itoa(n) }
