package server

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/authz"
	"github.com/pc30cc/simist/services/api/internal/security"
)

const (
	maxFailedLogins = 5
	lockoutFor      = 15 * time.Minute
	inviteValidFor  = 72 * time.Hour
)

type sessionRow struct {
	rawID     string
	hash      []byte
	userID    string
	state     string
	createdAt time.Time
	lastSeen  time.Time
	expiresAt time.Time
	reauthAt  *time.Time
}

func (s *Server) csrfToken(rawSessionID string) string {
	return security.MAC(s.cfg.SessionKey, "csrf", rawSessionID)
}

func (s *Server) recentlyAuthenticated(se *sessionRow) bool {
	return se.reauthAt != nil && s.now().Sub(*se.reauthAt) <= s.cfg.ReauthWindow
}

// authenticate loads the session and user from the cookie and checks the session's state against the route.
func (s *Server) authenticate(c *Ctx, rt Route) error {
	ck, err := c.R.Cookie(s.cfg.CookieName())
	if err != nil || len(ck.Value) < 40 || len(ck.Value) > 64 {
		return errUnauth
	}
	ctx := c.Context()
	se := &sessionRow{rawID: ck.Value, hash: security.HashToken(ck.Value)}
	u := &Principal{}
	var status string
	err = s.pool.QueryRow(ctx, `SELECT s.user_id, s.state, s.created_at, s.last_seen_at, s.expires_at, s.reauth_at,
			u.email, u.display_name, u.role, u.reseller_id, u.locale, u.totp_enabled, u.status
		FROM staff_sessions s JOIN staff_users u ON u.id = s.user_id
		WHERE s.id_hash = $1 AND s.revoked_at IS NULL`, se.hash).Scan(&se.userID, &se.state, &se.createdAt,
		&se.lastSeen, &se.expiresAt, &se.reauthAt, &u.Email, &u.DisplayName, &u.Role, &u.ResellerID, &u.Locale,
		&u.TOTPEnabled, &status)
	if errors.Is(err, pgx.ErrNoRows) {
		return errUnauth
	}
	if err != nil {
		return err
	}
	now := s.now()
	if now.After(se.expiresAt) || now.Sub(se.lastSeen) > s.cfg.SessionIdle || status != "ACTIVE" {
		s.pool.Exec(ctx, `UPDATE staff_sessions SET revoked_at = now() WHERE id_hash = $1`, se.hash) //nolint:errcheck
		return errUnauth
	}
	if u.ResellerID != nil {
		var rs string
		if err := s.pool.QueryRow(ctx, `SELECT status FROM resellers WHERE id = $1`, *u.ResellerID).Scan(&rs); err != nil {
			return err
		}
		if rs != "ACTIVE" {
			return &APIError{Status: 403, Code: "reseller_inactive", Message: "this reseller account is not active"}
		}
	}
	u.ID = se.userID
	c.User, c.Session = u, se
	if rt.Access == Full && se.state != "ACTIVE" {
		if se.state == "MFA_ENROLL" {
			return &APIError{Status: 401, Code: "mfa_enrollment_required", Message: "set up two-step verification first"}
		}
		return &APIError{Status: 401, Code: "mfa_required", Message: "enter your verification code"}
	}
	if now.Sub(se.lastSeen) > time.Minute {
		if _, err := s.pool.Exec(ctx, `UPDATE staff_sessions SET last_seen_at = $2 WHERE id_hash = $1`, se.hash, now); err != nil {
			return err
		}
	}
	return nil
}

func (s *Server) setSessionCookie(w http.ResponseWriter, raw string) {
	http.SetCookie(w, &http.Cookie{Name: s.cfg.CookieName(), Value: raw, Path: "/", HttpOnly: true,
		Secure: s.cfg.CookieSecure, SameSite: http.SameSiteStrictMode, MaxAge: int(s.cfg.SessionAbsolute.Seconds())})
}

func (s *Server) clearSessionCookie(w http.ResponseWriter) {
	http.SetCookie(w, &http.Cookie{Name: s.cfg.CookieName(), Value: "", Path: "/", HttpOnly: true,
		Secure: s.cfg.CookieSecure, SameSite: http.SameSiteStrictMode, MaxAge: -1})
}

// newSession creates a session row in tx and sets the cookie. A new random id is issued at every login and at
// every privilege step (MFA done), so a session id fixed before sign-in is never promoted.
func (s *Server) newSession(c *Ctx, userID, state string, reauth bool) (string, error) {
	raw := security.RandomToken(32)
	now := s.now()
	var reauthAt *time.Time
	if reauth {
		reauthAt = &now
	}
	ua := c.R.UserAgent()
	if len(ua) > 200 {
		ua = ua[:200]
	}
	_, err := c.Tx.Exec(c.Context(), `INSERT INTO staff_sessions (id_hash, user_id, state, created_at, last_seen_at,
		expires_at, reauth_at, ip, user_agent) VALUES ($1,$2,$3,$4,$4,$5,$6,$7,$8)`, security.HashToken(raw), userID,
		state, now, now.Add(s.cfg.SessionAbsolute), reauthAt, c.IP, ua)
	if err != nil {
		return "", err
	}
	s.setSessionCookie(c.W, raw)
	return raw, nil
}

// promote replaces the current session with a fresh ACTIVE one. freshReauth: the person has just given both factors
// (the MFA step after the password); otherwise the new session keeps the old session's re-auth time, so enrolling
// TOTP with only a cookie never opens the re-auth window (review B1).
func (s *Server) promote(c *Ctx, freshReauth bool) (string, error) {
	if _, err := c.Tx.Exec(c.Context(), `UPDATE staff_sessions SET revoked_at = now() WHERE id_hash = $1`,
		c.Session.hash); err != nil {
		return "", err
	}
	raw, err := s.newSession(c, c.User.ID, "ACTIVE", freshReauth)
	if err != nil || freshReauth || c.Session.reauthAt == nil {
		return raw, err
	}
	_, err = c.Tx.Exec(c.Context(), `UPDATE staff_sessions SET reauth_at = $2 WHERE id_hash = $1`,
		security.HashToken(raw), *c.Session.reauthAt)
	return raw, err
}

type sessionView struct {
	State       string             `json:"state"`
	CSRFToken   string             `json:"csrf_token"`
	User        userView           `json:"user"`
	Permissions []authz.Permission `json:"permissions"`
	ReauthUntil *time.Time         `json:"reauth_until"`
	Branding    Branding           `json:"branding"`
}

type userView struct {
	ID          string  `json:"id"`
	Email       string  `json:"email"`
	DisplayName string  `json:"display_name"`
	Role        string  `json:"role"`
	ResellerID  *string `json:"reseller_id"`
	Locale      string  `json:"locale"`
	MFAEnabled  bool    `json:"mfa_enabled"`
}

func (s *Server) viewSession(c *Ctx, raw, state string, reauthAt *time.Time) (sessionView, error) {
	perms := []authz.Permission{}
	if state == "ACTIVE" {
		perms = authz.Permissions(c.User.Role)
	}
	var until *time.Time
	if reauthAt != nil {
		t := reauthAt.Add(s.cfg.ReauthWindow)
		until = &t
	}
	b, err := s.branding(c.Context(), c.Q)
	if err != nil {
		return sessionView{}, err
	}
	u := c.User
	return sessionView{State: state, CSRFToken: s.csrfToken(raw), Permissions: perms, ReauthUntil: until,
		Branding: b, User: userView{u.ID, u.Email, u.DisplayName, string(u.Role), u.ResellerID, u.Locale, u.TOTPEnabled}}, nil
}

// ---- handlers ----

func (s *Server) handleSession(c *Ctx) error {
	v, err := s.viewSession(c, c.Session.rawID, c.Session.state, c.Session.reauthAt)
	if err != nil {
		return err
	}
	return c.JSON(200, v)
}

type loginReq struct {
	Email    string `json:"email"`
	Password string `json:"password"`
}

var invalidCredentials = &APIError{Status: 401, Code: "invalid_credentials",
	Message: "email or password is wrong, or the account is temporarily locked"}

// dummyHash is verified when the email is unknown, so the response time does not reveal which emails exist.
var dummyHash, _ = security.HashPassword("dummy-password-for-timing", security.DefaultArgon2)

func (s *Server) handleLogin(c *Ctx) error {
	var in loginReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	email := strings.ToLower(strings.TrimSpace(in.Email))
	now := s.now()
	if !s.limiter.allow("login-ip:"+c.IPKey, 10, 10, now) || !s.limiter.allow("login-email:"+email, 5, 5, now) {
		return errRateLimited
	}
	if len(in.Password) > 1024 {
		return invalidCredentials
	}
	ctx := c.Context()
	var id, status string
	var role authz.Role
	var hash *string
	var totp bool
	var failed int
	var locked *time.Time
	err := c.Tx.QueryRow(ctx, `SELECT id, status, role, password_hash, totp_enabled, failed_logins, locked_until
		FROM staff_users WHERE lower(email) = $1 FOR UPDATE`, email).Scan(&id, &status, &role, &hash, &totp, &failed, &locked)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && (hash == nil || status != "ACTIVE")) {
		// Same work and the same answer as a real account, including 503 busy when Argon2 is saturated (review N8).
		if _, _, err := s.verifyPassword(c, in.Password, dummyHash); err != nil {
			return err
		}
		return invalidCredentials
	}
	if err != nil {
		return err
	}
	if locked != nil && now.Before(*locked) {
		// Same work and the same answer as a real account, including 503 busy when Argon2 is saturated (review N8).
		if _, _, err := s.verifyPassword(c, in.Password, dummyHash); err != nil {
			return err
		}
		return invalidCredentials
	}
	ok, rehash, err := s.verifyPassword(c, in.Password, *hash)
	if err != nil {
		return err
	}
	if !ok {
		s.recordFailure(ctx, id, string(role), c)
		return invalidCredentials
	}
	if rehash {
		if nh, err := s.hashPassword(c, in.Password); err == nil {
			if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET password_hash = $2 WHERE id = $1`, id, nh); err != nil {
				return err
			}
		}
	}
	// The failure counter is cleared only by a full sign-in: with TOTP, after the code (handleMFAVerify). Otherwise
	// password, wrong codes, password again … would never lock the account (review B2).
	if totp {
		if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET last_login_at = $2 WHERE id = $1`, id, now); err != nil {
			return err
		}
	} else if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET failed_logins = 0, locked_until = NULL, last_login_at = $2
		WHERE id = $1`, id, now); err != nil {
		return err
	}
	st, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	state := "ACTIVE"
	switch {
	case totp:
		state = "MFA_PENDING" // enrolled users always give their code, whatever the policy
	case st.RequireMFA && role.MFAEnforceable():
		state = "MFA_ENROLL"
	}
	raw, err := s.newSession(c, id, state, state == "ACTIVE")
	if err != nil {
		return err
	}
	if err := s.loadUser(c, id); err != nil {
		return err
	}
	c.Session = &sessionRow{rawID: raw, hash: security.HashToken(raw), userID: id, state: state}
	if err := c.Audit("auth.login", "staff_user", id, "password accepted", nil, map[string]any{"next": state}); err != nil {
		return err
	}
	var reauth *time.Time
	if state == "ACTIVE" {
		reauth = &now
	}
	v, err := s.viewSession(c, raw, state, reauth)
	if err != nil {
		return err
	}
	return c.JSON(200, v)
}

// recordFailure counts a failed password or code outside the request transaction (which is rolled back) and locks
// the account after maxFailedLogins in a row.
// It runs after the request transaction has been rolled back (Ctx.onFail), so it never waits on that
// transaction's row locks.
func (s *Server) recordFailure(ctx context.Context, userID, role string, c *Ctx) {
	c.onFail = append(c.onFail, func() { s.doRecordFailure(ctx, userID, c) })
}

var errBusy = &APIError{Status: 503, Code: "busy", Message: "the server is busy; try again in a moment"}

// verifyPassword checks a password under the request's context. A malformed stored hash counts as no match (as
// before); a full Argon2 queue gives 503 busy, never a counted failure.
func (s *Server) verifyPassword(c *Ctx, pw, hash string) (ok, rehash bool, err error) {
	ok, rehash, err = security.VerifyPasswordCtx(c.Context(), pw, hash, s.argon)
	if errors.Is(err, security.ErrBusy) {
		return false, false, errBusy
	}
	if err != nil {
		return false, false, nil
	}
	return ok, rehash, nil
}

func (s *Server) hashPassword(c *Ctx, pw string) (string, error) {
	h, err := security.HashPasswordCtx(c.Context(), pw, s.argon)
	if errors.Is(err, security.ErrBusy) {
		return "", errBusy
	}
	return h, err
}

// userLocked reports whether the staff account is inside its lockout. Re-auth and password change refuse a locked
// account before checking anything, like sign-in (review N1).
func (s *Server) userLocked(c *Ctx) (bool, error) {
	var locked *time.Time
	if err := c.Tx.QueryRow(c.Context(), `SELECT locked_until FROM staff_users WHERE id = $1`, c.User.ID).
		Scan(&locked); err != nil {
		return false, err
	}
	return locked != nil && s.now().Before(*locked), nil
}

func (s *Server) doRecordFailure(ctx context.Context, userID string, c *Ctx) {
	now := s.now()
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		var failed int
		if err := tx.QueryRow(ctx, `UPDATE staff_users SET failed_logins = failed_logins + 1 WHERE id = $1
			RETURNING failed_logins`, userID).Scan(&failed); err != nil {
			return err
		}
		if failed < maxFailedLogins {
			return nil
		}
		until := now.Add(lockoutFor)
		if _, err := tx.Exec(ctx, `UPDATE staff_users SET failed_logins = 0, locked_until = $2 WHERE id = $1`,
			userID, until); err != nil {
			return err
		}
		// A half-signed-in session must not keep taking code guesses while the account is locked.
		if _, err := tx.Exec(ctx, `UPDATE staff_sessions SET revoked_at = $2 WHERE user_id = $1 AND state <> 'ACTIVE'
			AND revoked_at IS NULL`, userID, now); err != nil {
			return err
		}
		// Signed-in sessions stay signed in but lose any re-auth window: a stolen cookie that caused the lockout
		// cannot keep using sensitive actions, and re-auth itself is refused until the lock ends (review N1).
		if _, err := tx.Exec(ctx, `UPDATE staff_sessions SET reauth_at = NULL WHERE user_id = $1 AND revoked_at IS NULL`,
			userID); err != nil {
			return err
		}
		sub := &Ctx{R: c.R, Tx: tx, RequestID: c.RequestID, IP: c.IP}
		return sub.Audit("auth.lockout", "staff_user", userID, "too many failed sign-in attempts", nil,
			map[string]any{"locked_until": until.UTC().Format(time.RFC3339)})
	})
	if err != nil {
		s.log.Error("record login failure", "err", err)
	}
}

func (s *Server) loadUser(c *Ctx, id string) error {
	u := &Principal{ID: id}
	err := c.Q.QueryRow(c.Context(), `SELECT email, display_name, role, reseller_id, locale, totp_enabled
		FROM staff_users WHERE id = $1`, id).Scan(&u.Email, &u.DisplayName, &u.Role, &u.ResellerID, &u.Locale, &u.TOTPEnabled)
	c.User = u
	return err
}

type codeReq struct {
	Code         string `json:"code"`
	RecoveryCode string `json:"recovery_code"`
}

// checkSecondFactor verifies a TOTP code (refusing replays) or consumes a recovery code, inside c.Tx.
func (s *Server) checkSecondFactor(c *Ctx, in codeReq) (bool, error) {
	ctx := c.Context()
	if in.RecoveryCode != "" {
		norm := security.NormalizeRecoveryCode(in.RecoveryCode)
		tag, err := c.Tx.Exec(ctx, `UPDATE staff_recovery_codes SET used_at = now()
			WHERE id = (SELECT id FROM staff_recovery_codes WHERE user_id = $1 AND code_hash = $2 AND used_at IS NULL
			LIMIT 1)`, c.User.ID, security.HashToken(norm))
		if err != nil {
			return false, err
		}
		return tag.RowsAffected() == 1, nil
	}
	var sealed []byte
	var last int64
	var enabled bool
	if err := c.Tx.QueryRow(ctx, `SELECT totp_secret_enc, totp_last_step, totp_enabled FROM staff_users WHERE id = $1
		FOR UPDATE`, c.User.ID).Scan(&sealed, &last, &enabled); err != nil {
		return false, err
	}
	if !enabled || sealed == nil {
		return false, nil
	}
	secret, err := s.box.Open(sealed, []byte("totp:"+c.User.ID))
	if err != nil {
		return false, err
	}
	step, ok := security.VerifyTOTP(string(secret), in.Code, s.now(), last)
	if !ok {
		return false, nil
	}
	_, err = c.Tx.Exec(ctx, `UPDATE staff_users SET totp_last_step = $2 WHERE id = $1`, c.User.ID, step)
	return err == nil, err
}

var invalidCode = &APIError{Status: 401, Code: "invalid_code", Message: "the code is wrong or was already used"}

func (s *Server) handleMFAVerify(c *Ctx) error {
	if c.Session.state != "MFA_PENDING" {
		return conflict("no verification step is pending")
	}
	if !s.limiter.allow("mfa:"+c.User.ID, 5, 5, s.now()) {
		return errRateLimited
	}
	var locked *time.Time
	if err := c.Tx.QueryRow(c.Context(), `SELECT locked_until FROM staff_users WHERE id = $1`, c.User.ID).Scan(&locked); err != nil {
		return err
	}
	if locked != nil && locked.After(s.now()) {
		return invalidCode // same answer as a wrong code: the lock is not revealed to a guesser
	}
	var in codeReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	ok, err := s.checkSecondFactor(c, in)
	if err != nil {
		return err
	}
	if !ok {
		s.recordFailure(c.Context(), c.User.ID, string(c.User.Role), c)
		return invalidCode
	}
	raw, err := s.promote(c, true) // password and code just given
	if err != nil {
		return err
	}
	// A full sign-in: only now is the failure counter cleared (review B2).
	if _, err := c.Tx.Exec(c.Context(), `UPDATE staff_users SET failed_logins = 0, locked_until = NULL WHERE id = $1`,
		c.User.ID); err != nil {
		return err
	}
	method := "totp"
	if in.RecoveryCode != "" {
		method = "recovery_code"
	}
	if err := c.Audit("auth.mfa_verified", "staff_user", c.User.ID, "second factor accepted", nil,
		map[string]any{"method": method}); err != nil {
		return err
	}
	now := s.now()
	v, err := s.viewSession(c, raw, "ACTIVE", &now)
	if err != nil {
		return err
	}
	return c.JSON(200, v)
}

// handleMFASetup issues a new secret (not yet active). Allowed while enrolling, or for a user without MFA.
// errReauth: the same answer as a Reauth route, so the panel's re-auth dialog appears.
var errReauth = &APIError{Status: 403, Code: "reauth_required", Message: "confirm your password and code again"}

// voluntaryNeedsReauth: enrolling from an ACTIVE session (voluntary, from "My account") needs a recent password;
// a session in MFA_ENROLL has just given the password at sign-in.
func (s *Server) voluntaryNeedsReauth(c *Ctx) error {
	if c.Session.state == "ACTIVE" && !s.recentlyAuthenticated(c.Session) {
		return errReauth
	}
	return nil
}

func (s *Server) handleMFASetup(c *Ctx) error {
	if c.User.TOTPEnabled {
		return conflict("two-step verification is already active; a super_admin can reset it")
	}
	if err := s.voluntaryNeedsReauth(c); err != nil {
		return err
	}
	b, err := s.branding(c.Context(), c.Tx)
	if err != nil {
		return err
	}
	secret, uri, err := security.NewTOTPSecret(b.AppName+" Panel", c.User.Email)
	if err != nil {
		return err
	}
	sealed, err := s.box.Seal([]byte(secret), []byte("totp:"+c.User.ID))
	if err != nil {
		return err
	}
	if _, err := c.Tx.Exec(c.Context(), `UPDATE staff_users SET totp_secret_enc = $2, totp_last_step = 0 WHERE id = $1`,
		c.User.ID, sealed); err != nil {
		return err
	}
	return c.JSON(200, map[string]string{"secret": secret, "otpauth_uri": uri})
}

func (s *Server) handleMFAActivate(c *Ctx) error {
	if c.User.TOTPEnabled {
		return conflict("two-step verification is already active")
	}
	if err := s.voluntaryNeedsReauth(c); err != nil {
		return err
	}
	if !s.limiter.allow("mfa:"+c.User.ID, 5, 5, s.now()) {
		return errRateLimited
	}
	var in struct {
		Code            string `json:"code"`
		CurrentPassword string `json:"current_password"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	ctx := c.Context()
	var sealed []byte
	var pwHash *string
	var locked *time.Time
	if err := c.Tx.QueryRow(ctx, `SELECT totp_secret_enc, password_hash, locked_until FROM staff_users WHERE id = $1
		FOR UPDATE`, c.User.ID).Scan(&sealed, &pwHash, &locked); err != nil {
		return err
	}
	// Turning on two-step from a signed-in session also needs the current password: a cookie stolen inside the
	// re-auth window must not be able to enrol the thief's authenticator and lock the owner out (review N2).
	if c.Session.state == "ACTIVE" {
		if locked != nil && s.now().Before(*locked) || len(in.CurrentPassword) > 1024 {
			return invalidCredentials
		}
		ok, _, err := s.verifyPassword(c, in.CurrentPassword, deref(pwHash))
		if err != nil {
			return err
		}
		if !ok {
			s.recordFailure(ctx, c.User.ID, string(c.User.Role), c)
			return invalidCredentials
		}
	}
	if sealed == nil {
		return conflict("start the setup first")
	}
	secret, err := s.box.Open(sealed, []byte("totp:"+c.User.ID))
	if err != nil {
		return err
	}
	step, ok := security.VerifyTOTP(string(secret), in.Code, s.now(), 0)
	if !ok {
		return invalidCode
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET totp_enabled = true, totp_last_step = $2 WHERE id = $1`,
		c.User.ID, step); err != nil {
		return err
	}
	codes, err := s.newRecoveryCodes(c)
	if err != nil {
		return err
	}
	c.User.TOTPEnabled = true
	raw, err := s.promote(c, false)
	if err != nil {
		return err
	}
	if err := c.Audit("auth.mfa_enrolled", "staff_user", c.User.ID, "two-step verification set up", nil, nil); err != nil {
		return err
	}
	v, err := s.viewSession(c, raw, "ACTIVE", c.Session.reauthAt)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"session": v, "recovery_codes": codes})
}

// handleMFADisable lets a user turn off their own TOTP while the policy does not require it (re-auth needed).
func (s *Server) handleMFADisable(c *Ctx) error {
	st, err := s.settings(c.Context(), c.Tx)
	if err != nil {
		return err
	}
	if st.RequireMFA && c.User.Role.MFAEnforceable() {
		return conflict("two-step verification is required for your role")
	}
	if !c.User.TOTPEnabled {
		return conflict("two-step verification is not active")
	}
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET totp_enabled = false, totp_secret_enc = NULL, totp_last_step = 0,
		updated_at = now() WHERE id = $1`, c.User.ID); err != nil {
		return err
	}
	if _, err := c.Tx.Exec(ctx, `DELETE FROM staff_recovery_codes WHERE user_id = $1`, c.User.ID); err != nil {
		return err
	}
	return c.Audit("auth.mfa_disabled", "staff_user", c.User.ID, "two-step verification turned off by its owner", nil, nil)
}

func (s *Server) newRecoveryCodes(c *Ctx) ([]string, error) {
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `DELETE FROM staff_recovery_codes WHERE user_id = $1`, c.User.ID); err != nil {
		return nil, err
	}
	codes := make([]string, 10)
	for i := range codes {
		codes[i] = security.RecoveryCode()
		if _, err := c.Tx.Exec(ctx, `INSERT INTO staff_recovery_codes (user_id, code_hash) VALUES ($1, $2)`, c.User.ID,
			security.HashToken(security.NormalizeRecoveryCode(codes[i]))); err != nil {
			return nil, err
		}
	}
	return codes, nil
}

type reauthReq struct {
	Password     string `json:"password"`
	Code         string `json:"code"`
	RecoveryCode string `json:"recovery_code"`
}

// handleReauth confirms the password (and the second factor when enabled) for sensitive actions.
func (s *Server) handleReauth(c *Ctx) error {
	if !s.limiter.allow("reauth:"+c.User.ID, 5, 5, s.now()) {
		return errRateLimited
	}
	var in reauthReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if locked, err := s.userLocked(c); err != nil {
		return err
	} else if locked {
		return invalidCredentials
	}
	ctx := c.Context()
	var hash string
	if err := c.Tx.QueryRow(ctx, `SELECT password_hash FROM staff_users WHERE id = $1`, c.User.ID).Scan(&hash); err != nil {
		return err
	}
	ok, _, err := s.verifyPassword(c, in.Password, hash)
	if err != nil {
		return err
	}
	if !ok {
		s.recordFailure(ctx, c.User.ID, string(c.User.Role), c)
		return invalidCredentials
	}
	if c.User.TOTPEnabled {
		ok, err := s.checkSecondFactor(c, codeReq{Code: in.Code, RecoveryCode: in.RecoveryCode})
		if err != nil {
			return err
		}
		if !ok {
			s.recordFailure(ctx, c.User.ID, string(c.User.Role), c)
			return invalidCode
		}
	}
	now := s.now()
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_sessions SET reauth_at = $2 WHERE id_hash = $1`, c.Session.hash, now); err != nil {
		return err
	}
	until := now.Add(s.cfg.ReauthWindow)
	return c.JSON(200, map[string]any{"reauth_until": until})
}

func (s *Server) handleLogout(c *Ctx) error {
	if _, err := c.Tx.Exec(c.Context(), `UPDATE staff_sessions SET revoked_at = now() WHERE id_hash = $1`,
		c.Session.hash); err != nil {
		return err
	}
	s.clearSessionCookie(c.W)
	return nil
}

func (s *Server) handleRevokeOtherSessions(c *Ctx) error {
	tag, err := c.Tx.Exec(c.Context(), `UPDATE staff_sessions SET revoked_at = now()
		WHERE user_id = $1 AND id_hash <> $2 AND revoked_at IS NULL`, c.User.ID, c.Session.hash)
	if err != nil {
		return err
	}
	if err := c.Audit("auth.sessions_revoked", "staff_user", c.User.ID, "signed out other sessions", nil,
		map[string]any{"count": tag.RowsAffected()}); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"revoked": tag.RowsAffected()})
}

func (s *Server) handleChangePassword(c *Ctx) error {
	if !s.limiter.allow("pw:"+c.User.ID, 5, 5, s.now()) {
		return errRateLimited
	}
	if locked, err := s.userLocked(c); err != nil {
		return err
	} else if locked {
		return invalidCredentials
	}
	var in struct {
		CurrentPassword string `json:"current_password"`
		NewPassword     string `json:"new_password"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	// The current password as well as the re-auth window: a stolen session alone cannot take the account over.
	var cur *string
	if err := c.Tx.QueryRow(c.Context(), `SELECT password_hash FROM staff_users WHERE id = $1`, c.User.ID).Scan(&cur); err != nil {
		return err
	}
	if len(in.CurrentPassword) > 1024 {
		return invalidCredentials
	}
	if ok, _, err := s.verifyPassword(c, in.CurrentPassword, deref(cur)); err != nil {
		return err
	} else if !ok {
		s.recordFailure(c.Context(), c.User.ID, string(c.User.Role), c)
		return invalidCredentials
	}
	if err := security.CheckPasswordPolicy(in.NewPassword); err != nil {
		return badRequest("new_password", err.Error())
	}
	h, err := s.hashPassword(c, in.NewPassword)
	if err != nil {
		return err
	}
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET password_hash = $2, password_changed_at = now(), updated_at = now()
		WHERE id = $1`, c.User.ID, h); err != nil {
		return err
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_sessions SET revoked_at = now() WHERE user_id = $1 AND id_hash <> $2
		AND revoked_at IS NULL`, c.User.ID, c.Session.hash); err != nil {
		return err
	}
	return c.Audit("auth.password_changed", "staff_user", c.User.ID, "password changed by its owner", nil, nil)
}

func (s *Server) handleSetLocale(c *Ctx) error {
	var in struct {
		Locale string `json:"locale"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if in.Locale != "fa" && in.Locale != "en" {
		return badRequest("locale", "locale must be fa or en")
	}
	_, err := c.Tx.Exec(c.Context(), `UPDATE staff_users SET locale = $2 WHERE id = $1`, c.User.ID, in.Locale)
	return err
}

// ---- invitations (first password, or a password reset issued by a super_admin) ----

func (s *Server) inviteLookup(ctx context.Context, q querier, token string, forUpdate bool) (userID, email, name string, err error) {
	sql := `SELECT u.id, u.email, u.display_name FROM staff_invites i JOIN staff_users u ON u.id = i.user_id
		WHERE i.token_hash = $1 AND i.used_at IS NULL AND i.expires_at > $2 AND u.status <> 'DISABLED'`
	if forUpdate {
		sql += ` FOR UPDATE OF i`
	}
	err = q.QueryRow(ctx, sql, security.HashToken(token), s.now()).Scan(&userID, &email, &name)
	if errors.Is(err, pgx.ErrNoRows) {
		err = &APIError{Status: 404, Code: "invite_invalid", Message: "this link is invalid, used or expired"}
	}
	return
}

func (s *Server) handleInviteInfo(c *Ctx) error {
	if !s.limiter.allow("invite-ip:"+c.IPKey, 20, 10, s.now()) {
		return errRateLimited
	}
	var in struct {
		Token string `json:"token"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	_, email, name, err := s.inviteLookup(c.Context(), c.Tx, in.Token, false)
	if err != nil {
		return err
	}
	b, err := s.branding(c.Context(), c.Tx)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"email": email, "display_name": name, "branding": b})
}

func (s *Server) handleInviteAccept(c *Ctx) error {
	if !s.limiter.allow("invite-ip:"+c.IPKey, 20, 10, s.now()) {
		return errRateLimited
	}
	var in struct {
		Token    string `json:"token"`
		Password string `json:"password"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := security.CheckPasswordPolicy(in.Password); err != nil {
		return badRequest("password", err.Error())
	}
	ctx := c.Context()
	uid, _, _, err := s.inviteLookup(ctx, c.Tx, in.Token, true)
	if err != nil {
		return err
	}
	h, err := s.hashPassword(c, in.Password)
	if err != nil {
		return err
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_invites SET used_at = now() WHERE token_hash = $1`,
		security.HashToken(in.Token)); err != nil {
		return err
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_users SET password_hash = $2, status = 'ACTIVE', password_changed_at = now(),
		failed_logins = 0, locked_until = NULL, updated_at = now() WHERE id = $1`, uid, h); err != nil {
		return err
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE staff_sessions SET revoked_at = now() WHERE user_id = $1 AND revoked_at IS NULL`,
		uid); err != nil {
		return err
	}
	sub := *c
	sub.User = &Principal{ID: uid, Role: "invitee"}
	return sub.Audit("auth.invite_accepted", "staff_user", uid, "password set from an invitation link", nil, nil)
}

func deref(p *string) string {
	if p == nil {
		return ""
	}
	return *p
}
