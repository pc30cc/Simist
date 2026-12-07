package server

// Customer accounts (owner decision D24 item 9; ADR-0012 §9): sign-up and sign-in with email and password, email
// verification with resend, password reset, email change, sign-out everywhere, deletion with a grace period, consent
// records. Web uses a host-only cookie plus a CSRF token; the mobile apps use a short-lived access token and a
// rotating refresh token bound to a random installation id. Nothing here touches the local phone link.

import (
	"context"
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/mail"
	"github.com/pc30cc/simist/services/api/internal/security"
)

const (
	verifyValidFor      = 48 * time.Hour
	resetValidFor       = time.Hour
	emailChangeValidFor = 24 * time.Hour
	accessValidFor      = 15 * time.Minute
	refreshValidFor     = 60 * 24 * time.Hour
	appAbsolute         = 180 * 24 * time.Hour
	webIdle             = 14 * 24 * time.Hour
	webAbsolute         = 30 * 24 * time.Hour
	customerMaxFailures = 10
	tokenCooldown       = time.Minute
	tokensPerHour       = 5
)

type CustomerPrincipal struct {
	ID        string
	Email     string
	Locale    string
	Status    string
	SessionID string
	Kind      string // web | app
	rawCookie string
}

var reUUIDv4 = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`)

func (s *Server) customerCSRF(raw string) string {
	return security.MAC(s.cfg.SessionKey, "customer-csrf", raw)
}

// authenticateCustomer accepts "Authorization: Bearer <access token>" (apps) or the customer cookie (web).
func (s *Server) authenticateCustomer(c *Ctx) (viaCookie bool, err error) {
	ctx := c.Context()
	now := s.now()
	p := &CustomerPrincipal{}
	var lastSeen, expires time.Time
	if h := c.R.Header.Get("Authorization"); strings.HasPrefix(h, "Bearer ") {
		tok := strings.TrimPrefix(h, "Bearer ")
		if len(tok) < 40 || len(tok) > 80 {
			return false, errUnauth
		}
		var accessExp *time.Time
		err = s.pool.QueryRow(ctx, `SELECT cs.id, cs.kind, cs.access_expires_at, cs.expires_at, cs.last_seen_at,
				a.id, a.email, a.locale, a.status
			FROM customer_sessions cs JOIN customer_accounts a ON a.id = cs.account_id
			WHERE cs.access_hash = $1 AND cs.revoked_at IS NULL`, security.HashToken(tok)).
			Scan(&p.SessionID, &p.Kind, &accessExp, &expires, &lastSeen, &p.ID, &p.Email, &p.Locale, &p.Status)
		if err != nil || accessExp == nil || now.After(*accessExp) || now.After(expires) {
			return false, &APIError{Status: 401, Code: "unauthenticated", Message: "access token missing, invalid or expired"}
		}
	} else {
		ck, cerr := c.R.Cookie(s.cfg.CustomerCookieName())
		if cerr != nil || len(ck.Value) < 40 || len(ck.Value) > 64 {
			return false, errUnauth
		}
		viaCookie = true
		p.rawCookie = ck.Value
		err = s.pool.QueryRow(ctx, `SELECT cs.id, cs.kind, cs.expires_at, cs.last_seen_at, a.id, a.email, a.locale, a.status
			FROM customer_sessions cs JOIN customer_accounts a ON a.id = cs.account_id
			WHERE cs.web_hash = $1 AND cs.revoked_at IS NULL`, security.HashToken(ck.Value)).
			Scan(&p.SessionID, &p.Kind, &expires, &lastSeen, &p.ID, &p.Email, &p.Locale, &p.Status)
		if err != nil || now.After(expires) || now.Sub(lastSeen) > webIdle {
			return true, errUnauth
		}
	}
	if p.Status == "DELETED" {
		return viaCookie, errUnauth
	}
	if now.Sub(lastSeen) > time.Minute {
		if _, err := s.pool.Exec(ctx, `UPDATE customer_sessions SET last_seen_at = $2 WHERE id = $1`, p.SessionID, now); err != nil {
			return viaCookie, err
		}
	}
	c.Cust = p
	return viaCookie, nil
}

// ---- mail outbox ----

func (s *Server) enqueueMail(c *Ctx, to, template, locale, path string, days int) error {
	b, err := s.branding(c.Context(), c.Tx)
	if err != nil {
		return err
	}
	link := ""
	if path != "" {
		link = "https://" + b.PublicDomain + path
	}
	subj, text, html, err := mail.Render(template, mail.Data{AppName: b.AppName, Domain: b.PublicDomain, Link: link,
		Days: days, Locale: locale})
	if err != nil {
		return err
	}
	_, err = c.Tx.Exec(c.Context(), `INSERT INTO mail_outbox (to_addr, template, subject, text_body, html_body)
		VALUES ($1,$2,$3,$4,$5)`, to, template, subj, text, html)
	return err
}

// mailHourlyCap: at most this many messages leave per hour (all recipients together).
const mailHourlyCap = 300

// DeliverMail sends due outbox messages. After a successful send the bodies are cleared, so single-use links do not
// stay in the database. Failures back off exponentially (1 min .. 6 h) and stop after 10 attempts.
func (s *Server) DeliverMail(ctx context.Context) (sent int, err error) {
	snd, err := s.pendingMailSender(ctx)
	if err != nil || snd == nil {
		return 0, err // on hold: messages wait without spending attempts
	}
	// A global ceiling on outgoing mail per hour, so abuse of sign-up, resend or reset cannot burn the provider's
	// quota or reputation; the rest waits for the next hour (per-address limits stay the first line).
	var lastHour int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM mail_outbox WHERE sent_at > $1`, s.now().Add(-time.Hour)).
		Scan(&lastHour); err != nil {
		return 0, err
	}
	if lastHour >= mailHourlyCap {
		s.log.Warn("hourly mail cap reached; messages wait", "cap", mailHourlyCap)
		return 0, nil
	}
	type item struct {
		id                      int64
		to, subject, text, html string
		attempts                int
	}
	err = pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		items, err := collect(ctx, tx, `SELECT id, to_addr, subject, text_body, html_body, attempts FROM mail_outbox
			WHERE sent_at IS NULL AND failed_class IS NULL AND next_attempt_at <= $1 AND attempts < 10
			ORDER BY id LIMIT 20 FOR UPDATE SKIP LOCKED`,
			[]any{s.now()}, func(r pgx.Rows) (item, error) {
				var it item
				return it, r.Scan(&it.id, &it.to, &it.subject, &it.text, &it.html, &it.attempts)
			})
		if err != nil {
			return err
		}
		for _, it := range items {
			sctx, cancel := context.WithTimeout(ctx, 30*time.Second)
			serr := snd.Send(sctx, mail.Message{ID: strconv.FormatInt(it.id, 10), To: it.to, Subject: it.subject, Text: it.text,
				HTML: it.html})
			cancel()
			if serr == nil {
				sent++
				if _, err := tx.Exec(ctx, `UPDATE mail_outbox SET sent_at = $2, text_body = '', html_body = '',
					attempts = attempts + 1, last_error = NULL WHERE id = $1`, it.id, s.now()); err != nil {
					return err
				}
				continue
			}
			class, retryable := mail.Classify(serr)
			msg := serr.Error()
			if len(msg) > 300 {
				msg = msg[:300]
			}
			if !retryable {
				// The provider refused for good (bad key, unverified domain, invalid request): stop, keep the class
				// for the super admin's Email page. The bodies are cleared like a sent message.
				if _, err := tx.Exec(ctx, `UPDATE mail_outbox SET attempts = attempts + 1, failed_class = $2, last_error = $3,
					text_body = '', html_body = '' WHERE id = $1`, it.id, class, msg); err != nil {
					return err
				}
				continue
			}
			backoff := time.Minute << it.attempts
			if backoff > 6*time.Hour {
				backoff = 6 * time.Hour
			}
			if _, err := tx.Exec(ctx, `UPDATE mail_outbox SET attempts = attempts + 1, next_attempt_at = $2, last_error = $3
				WHERE id = $1`, it.id, s.now().Add(backoff), msg); err != nil {
				return err
			}
		}
		return nil
	})
	return sent, err
}

// ---- tokens sent by email ----

// issueEmailToken stores a new single-use token unless the account hit the cooldown or the hourly cap; ok=false
// means "nothing sent" (the caller still answers generically).
func (s *Server) issueEmailToken(c *Ctx, accountID, purpose string, newEmail *string, validFor time.Duration) (string, bool, error) {
	ctx := c.Context()
	var last *time.Time
	var n int
	if err := c.Tx.QueryRow(ctx, `SELECT max(created_at), count(*) FILTER (WHERE created_at > $3::timestamptz - interval '1 hour')
		FROM customer_email_tokens WHERE account_id = $1 AND purpose = $2`, accountID, purpose, s.now()).Scan(&last, &n); err != nil {
		return "", false, err
	}
	if (last != nil && s.now().Sub(*last) < tokenCooldown) || n >= tokensPerHour {
		return "", false, nil
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE customer_email_tokens SET used_at = $3 WHERE account_id = $1 AND purpose = $2
		AND used_at IS NULL`, accountID, purpose, s.now()); err != nil {
		return "", false, err
	}
	tok := security.RandomToken(32)
	if _, err := c.Tx.Exec(ctx, `INSERT INTO customer_email_tokens (token_hash, account_id, purpose, new_email, created_at,
		expires_at) VALUES ($1,$2,$3,$4,$5,$6)`, security.HashToken(tok), accountID, purpose, newEmail, s.now(),
		s.now().Add(validFor)); err != nil {
		return "", false, err
	}
	return tok, true, nil
}

func (s *Server) useEmailToken(c *Ctx, tok string, purposes ...string) (accountID, purpose string, newEmail *string, err error) {
	err = c.Tx.QueryRow(c.Context(), `UPDATE customer_email_tokens SET used_at = $2
		WHERE token_hash = $1 AND used_at IS NULL AND expires_at > $2 AND purpose = ANY($3)
		RETURNING account_id, purpose, new_email`, security.HashToken(tok), s.now(), purposes).Scan(&accountID, &purpose, &newEmail)
	if errors.Is(err, pgx.ErrNoRows) {
		err = &APIError{Status: 404, Code: "token_invalid", Message: "this link is invalid, used or expired"}
	}
	return
}

// ---- public endpoints ----

var genericAccepted = map[string]string{"result": "accepted"}

type signupReq struct {
	Email         string `json:"email"`
	Password      string `json:"password"`
	Locale        string `json:"locale"`
	AcceptTerms   string `json:"accept_terms_version"`
	AcceptPrivacy string `json:"accept_privacy_version"`
	ReferralCode  string `json:"referral_code"`
	Client        string `json:"client"` // web | app (sets created_via; informational)
}

// handleCustomerSignup answers the same for a new and an existing email. A new account gets a verification link;
// the owner of an existing one gets a notice instead (at most once an hour).
func (s *Server) handleCustomerSignup(c *Ctx) error {
	now := s.now()
	if !s.limiter.allow("c-signup-ip:"+c.IPKey, 5, 1, now) {
		return errRateLimited
	}
	var in signupReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	email := strings.ToLower(strings.TrimSpace(in.Email))
	if !validEmail(email) {
		return badRequest("email", "enter a valid email address")
	}
	if err := security.CheckPasswordPolicy(in.Password); err != nil {
		return badRequest("password", err.Error())
	}
	if in.Locale == "" {
		in.Locale = "fa"
	}
	if in.Locale != "fa" && in.Locale != "en" {
		return badRequest("locale", "fa or en")
	}
	ctx := c.Context()
	st, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	if in.AcceptTerms != st.TermsVersion || in.AcceptPrivacy != st.PrivacyVersion {
		return badRequest("accept_terms_version", "accept the current terms and privacy notice")
	}
	var rid *string
	if code := strings.ToUpper(strings.TrimSpace(in.ReferralCode)); code != "" {
		var id string
		if err := c.Tx.QueryRow(ctx, `SELECT id FROM resellers WHERE referral_code = $1 AND status = 'ACTIVE'`, code).Scan(&id); err == nil {
			rid = &id
		} else if !errors.Is(err, pgx.ErrNoRows) {
			return err
		}
	}
	// Hash first in every case, so new and existing emails take the same time.
	hash, err := s.hashPassword(c, in.Password)
	if err != nil {
		return err
	}
	var id string
	err = c.Tx.QueryRow(ctx, `INSERT INTO customer_accounts (email, locale, created_via, password_hash)
		VALUES ($1,$2,'app',$3) ON CONFLICT DO NOTHING RETURNING id`, email, in.Locale, hash).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		var existing, loc, status string
		var verified *time.Time
		if err := c.Tx.QueryRow(ctx, `SELECT id, locale, status, email_verified_at FROM customer_accounts
			WHERE lower(email) = $1`, email).Scan(&existing, &loc, &status, &verified); err != nil {
			return err
		}
		switch {
		case status == "DELETED":
		case verified == nil:
			// Not yet verified: behave like a resend (cooldown and hourly cap apply). The password is unchanged.
			tok, sent, err := s.issueEmailToken(c, existing, "verify", nil, verifyValidFor)
			if err != nil {
				return err
			}
			if sent {
				if err := s.enqueueMail(c, email, "verify", loc, "/my/verify#t="+tok, 0); err != nil {
					return err
				}
			}
		default:
			// Verified: tell the owner, at most once an hour.
			var recent int
			if err := c.Tx.QueryRow(ctx, `SELECT count(*) FROM mail_outbox WHERE to_addr = $1 AND template = 'signup_existing'
				AND created_at > $2`, email, now.Add(-time.Hour)).Scan(&recent); err != nil {
				return err
			}
			if recent == 0 {
				if err := s.enqueueMail(c, email, "signup_existing", loc, "/my/login", 0); err != nil {
					return err
				}
			}
		}
		return c.JSON(202, genericAccepted)
	}
	if err != nil {
		return err
	}
	for doc, ver := range map[string]string{"terms": in.AcceptTerms, "privacy": in.AcceptPrivacy} {
		if _, err := c.Tx.Exec(ctx, `INSERT INTO customer_consents (account_id, document, version, ip) VALUES ($1,$2,$3,$4)`,
			id, doc, ver, c.IP); err != nil {
			return err
		}
	}
	if rid != nil {
		if _, err := c.Tx.Exec(ctx, `INSERT INTO referral_attributions (account_id, reseller_id, source, consent_shown,
			attributed_at, window_ends_at) VALUES ($1,$2,'referral_code',true,$3,$4)`, id, *rid, now,
			now.AddDate(0, 0, st.AttributionWindowDays)); err != nil {
			return err
		}
	}
	tok, _, err := s.issueEmailToken(c, id, "verify", nil, verifyValidFor)
	if err != nil {
		return err
	}
	if err := s.enqueueMail(c, email, "verify", in.Locale, "/my/verify#t="+tok, 0); err != nil {
		return err
	}
	c.Cust = &CustomerPrincipal{ID: id}
	if err := c.Audit("customer.signup", "customer_account", id, "self-service sign-up",
		nil, map[string]any{"referral": rid != nil, "terms": in.AcceptTerms, "privacy": in.AcceptPrivacy}); err != nil {
		return err
	}
	return c.JSON(202, genericAccepted)
}

func (s *Server) handleCustomerVerify(c *Ctx) error {
	if !s.limiter.allow("c-token-ip:"+c.IPKey, 20, 10, s.now()) {
		return errRateLimited
	}
	var in struct {
		Token string `json:"token"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	id, purpose, newEmail, err := s.useEmailToken(c, in.Token, "verify", "email_change")
	if err != nil {
		return err
	}
	ctx := c.Context()
	c.Cust = &CustomerPrincipal{ID: id}
	if purpose == "email_change" {
		var old string
		if err := c.Tx.QueryRow(ctx, `SELECT email FROM customer_accounts WHERE id = $1`, id).Scan(&old); err != nil {
			return err
		}
		tag, err := c.Tx.Exec(ctx, `UPDATE customer_accounts SET email = $2, email_verified_at = $3, updated_at = $3
			WHERE id = $1 AND NOT EXISTS (SELECT 1 FROM customer_accounts o WHERE lower(o.email) = lower($2) AND o.id <> $1)`,
			id, *newEmail, s.now())
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return conflict("this address is already used by another account")
		}
		if err := c.Audit("customer.email_changed", "customer_account", id, "new address confirmed by link",
			map[string]string{"email": maskEmail(old)}, map[string]string{"email": maskEmail(*newEmail)}); err != nil {
			return err
		}
		return c.JSON(200, map[string]string{"result": "email_changed"})
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE customer_accounts SET email_verified_at = coalesce(email_verified_at, $2),
		updated_at = $2 WHERE id = $1`, id, s.now()); err != nil {
		return err
	}
	if err := c.Audit("customer.email_verified", "customer_account", id, "address confirmed by link", nil, nil); err != nil {
		return err
	}
	return c.JSON(200, map[string]string{"result": "verified"})
}

func (s *Server) lookupCustomerForMail(c *Ctx, email string) (id, locale, status string, verified bool, ok bool, err error) {
	var v *time.Time
	err = c.Tx.QueryRow(c.Context(), `SELECT id, locale, status, email_verified_at FROM customer_accounts
		WHERE lower(email) = $1`, strings.ToLower(strings.TrimSpace(email))).Scan(&id, &locale, &status, &v)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", "", "", false, false, nil
	}
	return id, locale, status, v != nil, err == nil && status != "DELETED", err
}

// handleCustomerResend: always the same answer; sends only to an existing, unverified, not deleted account,
// respecting the per-account cooldown and hourly cap and a per-IP limit.
func (s *Server) handleCustomerResend(c *Ctx) error {
	if !s.limiter.allow("c-resend-ip:"+c.IPKey, 5, 1, s.now()) {
		return errRateLimited
	}
	var in struct {
		Email string `json:"email"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	id, locale, _, verified, ok, err := s.lookupCustomerForMail(c, in.Email)
	if err != nil {
		return err
	}
	if ok && !verified {
		tok, sent, err := s.issueEmailToken(c, id, "verify", nil, verifyValidFor)
		if err != nil {
			return err
		}
		if sent {
			if err := s.enqueueMail(c, strings.ToLower(strings.TrimSpace(in.Email)), "verify", locale, "/my/verify#t="+tok, 0); err != nil {
				return err
			}
		}
	}
	return c.JSON(202, genericAccepted)
}

func (s *Server) handleCustomerResetStart(c *Ctx) error {
	if !s.limiter.allow("c-reset-ip:"+c.IPKey, 5, 1, s.now()) {
		return errRateLimited
	}
	var in struct {
		Email string `json:"email"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	id, locale, _, _, ok, err := s.lookupCustomerForMail(c, in.Email)
	if err != nil {
		return err
	}
	if ok {
		tok, sent, err := s.issueEmailToken(c, id, "reset", nil, resetValidFor)
		if err != nil {
			return err
		}
		if sent {
			if err := s.enqueueMail(c, strings.ToLower(strings.TrimSpace(in.Email)), "reset", locale, "/my/reset#t="+tok, 0); err != nil {
				return err
			}
		}
	}
	return c.JSON(202, genericAccepted)
}

func (s *Server) handleCustomerResetFinish(c *Ctx) error {
	if !s.limiter.allow("c-token-ip:"+c.IPKey, 20, 10, s.now()) {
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
	id, _, _, err := s.useEmailToken(c, in.Token, "reset")
	if err != nil {
		return err
	}
	h, err := s.hashPassword(c, in.Password)
	if err != nil {
		return err
	}
	ctx := c.Context()
	var email, locale string
	// The link proves control of the address, so it also counts as verification.
	if err := c.Tx.QueryRow(ctx, `UPDATE customer_accounts SET password_hash = $2, failed_logins = 0, locked_until = NULL,
		email_verified_at = coalesce(email_verified_at, $3), updated_at = $3 WHERE id = $1 RETURNING email, locale`,
		id, h, s.now()).Scan(&email, &locale); err != nil {
		return err
	}
	if err := s.revokeCustomerSessions(c, id, "", "password reset"); err != nil {
		return err
	}
	if err := s.enqueueMail(c, email, "password_changed", locale, "/my/login", 0); err != nil {
		return err
	}
	c.Cust = &CustomerPrincipal{ID: id}
	if err := c.Audit("customer.password_reset", "customer_account", id, "password reset by email link", nil, nil); err != nil {
		return err
	}
	return c.JSON(200, map[string]string{"result": "password_set"})
}

func (s *Server) revokeCustomerSessions(c *Ctx, accountID, exceptSession, reason string) error {
	_, err := c.Tx.Exec(c.Context(), `UPDATE customer_sessions SET revoked_at = $3, revoke_reason = $4
		WHERE account_id = $1 AND revoked_at IS NULL AND id::text <> $2`, accountID, exceptSession, s.now(), reason)
	return err
}

type customerLoginReq struct {
	Email          string `json:"email"`
	Password       string `json:"password"`
	Client         string `json:"client"`
	InstallationID string `json:"installation_id"`
}

type appTokens struct {
	AccessToken      string    `json:"access_token"`
	AccessExpiresIn  int       `json:"access_expires_in"`
	RefreshToken     string    `json:"refresh_token"`
	RefreshExpiresAt time.Time `json:"refresh_expires_at"`
	TokenType        string    `json:"token_type"`
}

var customerInvalid = &APIError{Status: 401, Code: "invalid_credentials",
	Message: "email or password is wrong, or the account is temporarily locked"}

func (s *Server) handleCustomerLogin(c *Ctx) error {
	var in customerLoginReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	email := strings.ToLower(strings.TrimSpace(in.Email))
	now := s.now()
	if !s.limiter.allow("c-login-ip:"+c.IPKey, 10, 10, now) || !s.limiter.allow("c-login-email:"+email, 5, 5, now) {
		return errRateLimited
	}
	if in.Client != "web" && in.Client != "app" {
		return badRequest("client", "web or app")
	}
	in.InstallationID = strings.ToLower(in.InstallationID)
	if in.Client == "app" && !reUUIDv4.MatchString(in.InstallationID) {
		return badRequest("installation_id", "a random UUID (version 4) created once per app installation")
	}
	if len(in.Password) > 1024 {
		return customerInvalid
	}
	ctx := c.Context()
	var id, status, locale string
	var hash *string
	var verified, locked *time.Time
	err := c.Tx.QueryRow(ctx, `SELECT id, status, locale, password_hash, email_verified_at, locked_until
		FROM customer_accounts WHERE lower(email) = $1`, email).Scan(&id, &status, &locale, &hash, &verified, &locked)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && (hash == nil || status == "DELETED")) ||
		(err == nil && locked != nil && now.Before(*locked)) {
		if _, _, err := s.verifyPassword(c, in.Password, dummyHash); err != nil {
			return err // 503 busy, as for an existing account (review N8)
		}
		return customerInvalid
	}
	if err != nil {
		return err
	}
	ok, _, err := s.verifyPassword(c, in.Password, *hash)
	if err != nil {
		return err
	}
	if !ok {
		c.onFail = append(c.onFail, func() { s.customerFailure(ctx, id) })
		return customerInvalid
	}
	if verified == nil {
		return &APIError{Status: 403, Code: "email_unverified", Message: "confirm your email address first"}
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE customer_accounts SET failed_logins = 0, locked_until = NULL WHERE id = $1`, id); err != nil {
		return err
	}
	ua := c.R.UserAgent()
	if len(ua) > 200 {
		ua = ua[:200]
	}
	c.Cust = &CustomerPrincipal{ID: id, Email: email, Locale: locale, Status: status, Kind: in.Client}
	if in.Client == "web" {
		raw := security.RandomToken(32)
		if err := c.Tx.QueryRow(ctx, `INSERT INTO customer_sessions (account_id, kind, web_hash, created_at, last_seen_at,
			expires_at, user_agent) VALUES ($1,'web',$2,$3,$3,$4,$5) RETURNING id`, id, security.HashToken(raw), now,
			now.Add(webAbsolute), ua).Scan(&c.Cust.SessionID); err != nil {
			return err
		}
		http.SetCookie(c.W, &http.Cookie{Name: s.cfg.CustomerCookieName(), Value: raw, Path: "/", HttpOnly: true,
			Secure: s.cfg.CookieSecure, SameSite: http.SameSiteLaxMode, MaxAge: int(webAbsolute.Seconds())})
		if err := c.Audit("customer.login", "customer_account", id, "signed in on the web", nil, nil); err != nil {
			return err
		}
		return c.JSON(200, map[string]any{"csrf_token": s.customerCSRF(raw), "account": s.customerAccountView(ctx, c.Tx, id)})
	}
	access, refresh := "at_"+security.RandomToken(32), "rt_"+security.RandomToken(32)
	if err := c.Tx.QueryRow(ctx, `INSERT INTO customer_sessions (account_id, kind, installation_id, access_hash,
		access_expires_at, refresh_hash, created_at, last_seen_at, expires_at, user_agent)
		VALUES ($1,'app',$2,$3,$4,$5,$6,$6,$7,$8) RETURNING id`, id, in.InstallationID, security.HashToken(access),
		now.Add(accessValidFor), security.HashToken(refresh), now, now.Add(refreshValidFor), ua).Scan(&c.Cust.SessionID); err != nil {
		return err
	}
	if err := c.Audit("customer.login", "customer_account", id, "signed in in the app", nil, nil); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"tokens": appTokens{access, int(accessValidFor.Seconds()), refresh,
		now.Add(refreshValidFor), "Bearer"}, "account": s.customerAccountView(ctx, c.Tx, id)})
}

func (s *Server) customerFailure(ctx context.Context, id string) {
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		var n int
		if err := tx.QueryRow(ctx, `UPDATE customer_accounts SET failed_logins = failed_logins + 1 WHERE id = $1
			RETURNING failed_logins`, id).Scan(&n); err != nil {
			return err
		}
		if n >= customerMaxFailures {
			_, err := tx.Exec(ctx, `UPDATE customer_accounts SET failed_logins = 0, locked_until = $2 WHERE id = $1`,
				id, s.now().Add(lockoutFor))
			return err
		}
		return nil
	})
	if err != nil {
		s.log.Error("customer login failure", "err", err)
	}
}

// refreshGrace: the immediately previous refresh token is accepted once more within this window, so a lost answer or
// an HTTP retry does not end the session (D24 item 9 contract review, WS-ACCOUNT question 1).
const refreshGrace = 60 * time.Second

// handleCustomerRefresh rotates the refresh token. The installation id must match the one bound at sign-in.
//   - The current refresh token: rotate (both tokens new).
//   - The immediately previous one, within refreshGrace of its rotation, once: rotate again; the pair issued in the
//     lost answer is discarded unseen.
//   - Any other rotated-away token (older, after the window, or a second grace use): evidence of a copy; the whole
//     session is revoked.
func (s *Server) handleCustomerRefresh(c *Ctx) error {
	if !s.limiter.allow("c-refresh-ip:"+c.IPKey, 30, 30, s.now()) {
		return errRateLimited
	}
	var in struct {
		RefreshToken   string `json:"refresh_token"`
		InstallationID string `json:"installation_id"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	ctx := c.Context()
	now := s.now()
	h := security.HashToken(in.RefreshToken)
	invalid := &APIError{Status: 401, Code: "refresh_invalid", Message: "sign in again"}
	var sid, accountID, inst string
	var created, expires time.Time
	var current []byte
	err := c.Tx.QueryRow(ctx, `SELECT id, account_id, installation_id::text, created_at, expires_at, refresh_hash
		FROM customer_sessions WHERE refresh_hash = $1 AND revoked_at IS NULL AND kind = 'app' FOR UPDATE`, h).
		Scan(&sid, &accountID, &inst, &created, &expires, &current)
	grace := false
	if errors.Is(err, pgx.ErrNoRows) {
		var usedSession string
		var graceUntil *time.Time
		var graceUsed, latest bool
		if c.Tx.QueryRow(ctx, `SELECT u.session_id, u.grace_until, u.grace_used,
				u.used_at = (SELECT max(x.used_at) FROM customer_refresh_used x WHERE x.session_id = u.session_id)
			FROM customer_refresh_used u WHERE u.token_hash = $1 FOR UPDATE`, h).
			Scan(&usedSession, &graceUntil, &graceUsed, &latest) != nil {
			return invalid
		}
		if !(latest && !graceUsed && graceUntil != nil && now.Before(*graceUntil)) {
			c.onFail = append(c.onFail, func() {
				s.pool.Exec(ctx, `UPDATE customer_sessions SET revoked_at = now(), revoke_reason = 'refresh token reuse'
					WHERE id = $1 AND revoked_at IS NULL`, usedSession) //nolint:errcheck
			})
			return invalid
		}
		err = c.Tx.QueryRow(ctx, `SELECT id, account_id, installation_id::text, created_at, expires_at, refresh_hash
			FROM customer_sessions WHERE id = $1 AND revoked_at IS NULL AND kind = 'app' FOR UPDATE`, usedSession).
			Scan(&sid, &accountID, &inst, &created, &expires, &current)
		if errors.Is(err, pgx.ErrNoRows) {
			return invalid
		}
		grace = true
	}
	if err != nil {
		return err
	}
	if now.After(expires) || !strings.EqualFold(inst, in.InstallationID) {
		return invalid
	}
	var status string
	if err := c.Tx.QueryRow(ctx, `SELECT status FROM customer_accounts WHERE id = $1`, accountID).Scan(&status); err != nil {
		return err
	}
	if status == "DELETED" {
		return invalid
	}
	if grace {
		// The answer with the current pair was lost: retire that pair (no grace for it) and mark the grace as spent.
		if _, err := c.Tx.Exec(ctx, `UPDATE customer_refresh_used SET grace_used = true WHERE token_hash = $1`, h); err != nil {
			return err
		}
		if _, err := c.Tx.Exec(ctx, `INSERT INTO customer_refresh_used (token_hash, session_id, used_at, grace_until, grace_used)
			VALUES ($1,$2,$3,NULL,true)`, current, sid, now); err != nil {
			return err
		}
	} else if _, err := c.Tx.Exec(ctx, `INSERT INTO customer_refresh_used (token_hash, session_id, used_at, grace_until)
		VALUES ($1,$2,$3,$4)`, h, sid, now, now.Add(refreshGrace)); err != nil {
		return err
	}
	access, refresh := "at_"+security.RandomToken(32), "rt_"+security.RandomToken(32)
	newExp := now.Add(refreshValidFor)
	if abs := created.Add(appAbsolute); newExp.After(abs) {
		newExp = abs
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE customer_sessions SET access_hash = $2, access_expires_at = $3, refresh_hash = $4,
		expires_at = $5, last_seen_at = $6 WHERE id = $1`, sid, security.HashToken(access), now.Add(accessValidFor),
		security.HashToken(refresh), newExp, now); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"tokens": appTokens{access, int(accessValidFor.Seconds()), refresh, newExp, "Bearer"}})
}

// ---- signed-in customer ----

type customerAccount struct {
	ID            string     `json:"id"`
	Email         string     `json:"email"`
	Locale        string     `json:"locale"`
	Status        string     `json:"status"`
	EmailVerified bool       `json:"email_verified"`
	DeletionDueAt *time.Time `json:"deletion_due_at"`
	CreatedAt     time.Time  `json:"created_at"`
}

func (s *Server) customerAccountView(ctx context.Context, q querier, id string) customerAccount {
	var a customerAccount
	var v *time.Time
	q.QueryRow(ctx, `SELECT id, email, locale, status, email_verified_at, deletion_due_at, created_at FROM customer_accounts
		WHERE id = $1`, id).Scan(&a.ID, &a.Email, &a.Locale, &a.Status, &v, &a.DeletionDueAt, &a.CreatedAt) //nolint:errcheck
	a.EmailVerified = v != nil
	return a
}

func (s *Server) handleCustomerSession(c *Ctx) error {
	out := map[string]any{"account": s.customerAccountView(c.Context(), c.Q, c.Cust.ID), "kind": c.Cust.Kind}
	if c.Cust.rawCookie != "" {
		out["csrf_token"] = s.customerCSRF(c.Cust.rawCookie)
	}
	return c.JSON(200, out)
}

type customerEntitlement struct {
	ProductSKU *string    `json:"product_sku"`
	NameFA     *string    `json:"name_fa"`
	NameEN     *string    `json:"name_en"`
	Source     string     `json:"source"`
	StartsAt   time.Time  `json:"starts_at"`
	EndsAt     *time.Time `json:"ends_at"`
}

type customerPurchase struct {
	ProductSKU  string    `json:"product_sku"`
	AmountMinor int64     `json:"amount_minor"`
	Currency    string    `json:"currency"`
	OccurredAt  time.Time `json:"occurred_at"`
	Refunded    bool      `json:"refunded"`
}

type customerSessionView struct {
	ID         string    `json:"id"`
	Kind       string    `json:"kind"`
	Current    bool      `json:"current"`
	CreatedAt  time.Time `json:"created_at"`
	LastSeenAt time.Time `json:"last_seen_at"`
	UserAgent  string    `json:"user_agent"`
}

// handleCustomerMe: the customer's own account, current licence, sanitized device pairs, purchases and sessions.
// This is what the apps read for their entitlement display; it is never needed by the local link.
func (s *Server) handleCustomerMe(c *Ctx) error {
	ctx := c.Context()
	id := c.Cust.ID
	ents, err := collect(ctx, c.Q, `SELECT p.sku, p.name_fa, p.name_en, g.source, g.starts_at, g.ends_at
		FROM entitlement_grants g LEFT JOIN products p ON p.id = g.product_id
		WHERE g.account_id = $1 AND g.starts_at <= $2 AND (g.ends_at IS NULL OR g.ends_at > $2)
		AND NOT EXISTS (SELECT 1 FROM entitlement_revocations v WHERE v.grant_id = g.id)
		ORDER BY g.ends_at DESC NULLS FIRST`, []any{id, s.now()}, func(r pgx.Rows) (customerEntitlement, error) {
		var e customerEntitlement
		return e, r.Scan(&e.ProductSKU, &e.NameFA, &e.NameEN, &e.Source, &e.StartsAt, &e.EndsAt)
	})
	if err != nil {
		return err
	}
	pairs, err := s.listPairs(ctx, c.Q, "p.account_id = $1 AND p.released_at IS NULL", id)
	if err != nil {
		return err
	}
	purchases, err := collect(ctx, c.Q, `SELECT p.sku, pu.amount_minor, pu.currency, pu.occurred_at,
		EXISTS (SELECT 1 FROM refunds r WHERE r.purchase_id = pu.id)
		FROM purchases pu JOIN products p ON p.id = pu.product_id
		WHERE pu.account_id = $1 AND pu.environment = 'production' ORDER BY pu.occurred_at DESC`, []any{id},
		func(r pgx.Rows) (customerPurchase, error) {
			var p customerPurchase
			return p, r.Scan(&p.ProductSKU, &p.AmountMinor, &p.Currency, &p.OccurredAt, &p.Refunded)
		})
	if err != nil {
		return err
	}
	sessions, err := collect(ctx, c.Q, `SELECT id, kind, created_at, last_seen_at, user_agent FROM customer_sessions
		WHERE account_id = $1 AND revoked_at IS NULL AND expires_at > now() ORDER BY last_seen_at DESC LIMIT 50`,
		[]any{id}, func(r pgx.Rows) (customerSessionView, error) {
			var v customerSessionView
			err := r.Scan(&v.ID, &v.Kind, &v.CreatedAt, &v.LastSeenAt, &v.UserAgent)
			v.Current = v.ID == c.Cust.SessionID
			return v, err
		})
	if err != nil {
		return err
	}
	// Device pairs: compatibility facts only (no ids that could identify a phone or a link).
	type pairOut struct {
		GatewayOS           string    `json:"gateway_os"`
		GatewayAppVersion   string    `json:"gateway_app_version"`
		CompanionOS         string    `json:"companion_os"`
		CompanionAppVersion string    `json:"companion_app_version"`
		Compatibility       string    `json:"compatibility"`
		AssignedAt          time.Time `json:"assigned_at"`
	}
	po := make([]pairOut, 0, len(pairs))
	for _, p := range pairs {
		po = append(po, pairOut{p.GatewayOS, p.GatewayAppVersion, p.CompanionOS, p.CompanionAppVersion, p.Compatibility, p.AssignedAt})
	}
	return c.JSON(200, map[string]any{"account": s.customerAccountView(ctx, c.Q, id), "entitlements": ents,
		"entitled": len(ents) > 0, "device_pairs": po, "purchases": purchases, "sessions": sessions,
		"payment_provider_connected": false})
}

func (s *Server) handleCustomerLogout(c *Ctx) error {
	if _, err := c.Tx.Exec(c.Context(), `UPDATE customer_sessions SET revoked_at = $2, revoke_reason = 'sign out'
		WHERE id = $1`, c.Cust.SessionID, s.now()); err != nil {
		return err
	}
	if c.Cust.rawCookie != "" {
		http.SetCookie(c.W, &http.Cookie{Name: s.cfg.CustomerCookieName(), Value: "", Path: "/", HttpOnly: true,
			Secure: s.cfg.CookieSecure, SameSite: http.SameSiteLaxMode, MaxAge: -1})
	}
	return nil
}

func (s *Server) handleCustomerLogoutAll(c *Ctx) error {
	if err := s.revokeCustomerSessions(c, c.Cust.ID, "", "signed out everywhere"); err != nil {
		return err
	}
	if c.Cust.rawCookie != "" {
		http.SetCookie(c.W, &http.Cookie{Name: s.cfg.CustomerCookieName(), Value: "", Path: "/", HttpOnly: true,
			Secure: s.cfg.CookieSecure, SameSite: http.SameSiteLaxMode, MaxAge: -1})
	}
	return c.Audit("customer.logout_all", "customer_account", c.Cust.ID, "signed out of every session", nil, nil)
}

func (s *Server) handleCustomerRevokeSession(c *Ctx) error {
	sid, err := c.pathID("id")
	if err != nil {
		return err
	}
	tag, err := c.Tx.Exec(c.Context(), `UPDATE customer_sessions SET revoked_at = $3, revoke_reason = 'revoked by owner'
		WHERE id = $1 AND account_id = $2 AND revoked_at IS NULL`, sid, c.Cust.ID, s.now())
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound
	}
	return nil
}

// checkCustomerPassword: the current password confirms sensitive changes; failures count towards the lockout.
func (s *Server) checkCustomerPassword(c *Ctx, pw string) error {
	if !s.limiter.allow("c-pw:"+c.Cust.ID, 5, 5, s.now()) {
		return errRateLimited
	}
	var hash string
	var locked *time.Time
	if err := c.Tx.QueryRow(c.Context(), `SELECT coalesce(password_hash, ''), locked_until FROM customer_accounts
		WHERE id = $1`, c.Cust.ID).Scan(&hash, &locked); err != nil {
		return err
	}
	// A locked account takes no more guesses here either, even from a signed-in session.
	if locked != nil && s.now().Before(*locked) {
		return &APIError{Status: 401, Code: "invalid_credentials", Message: "the current password is wrong"}
	}
	ok, _, err := s.verifyPassword(c, pw, hash)
	if err != nil {
		return err
	}
	if !ok {
		ctx, id := c.Context(), c.Cust.ID
		c.onFail = append(c.onFail, func() { s.customerFailure(ctx, id) })
		return &APIError{Status: 401, Code: "invalid_credentials", Message: "the current password is wrong"}
	}
	return nil
}

func (s *Server) handleCustomerPassword(c *Ctx) error {
	var in struct {
		CurrentPassword string `json:"current_password"`
		NewPassword     string `json:"new_password"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := s.checkCustomerPassword(c, in.CurrentPassword); err != nil {
		return err
	}
	if err := security.CheckPasswordPolicy(in.NewPassword); err != nil {
		return badRequest("new_password", err.Error())
	}
	h, err := s.hashPassword(c, in.NewPassword)
	if err != nil {
		return err
	}
	if _, err := c.Tx.Exec(c.Context(), `UPDATE customer_accounts SET password_hash = $2, updated_at = $3 WHERE id = $1`,
		c.Cust.ID, h, s.now()); err != nil {
		return err
	}
	if err := s.revokeCustomerSessions(c, c.Cust.ID, c.Cust.SessionID, "password changed"); err != nil {
		return err
	}
	if err := s.enqueueMail(c, c.Cust.Email, "password_changed", c.Cust.Locale, "/my/login", 0); err != nil {
		return err
	}
	return c.Audit("customer.password_changed", "customer_account", c.Cust.ID, "password changed by its owner", nil, nil)
}

func (s *Server) handleCustomerEmailChange(c *Ctx) error {
	var in struct {
		NewEmail string `json:"new_email"`
		Password string `json:"password"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := s.checkCustomerPassword(c, in.Password); err != nil {
		return err
	}
	ne := strings.ToLower(strings.TrimSpace(in.NewEmail))
	if !validEmail(ne) || ne == strings.ToLower(c.Cust.Email) {
		return badRequest("new_email", "enter a different valid email address")
	}
	tok, sent, err := s.issueEmailToken(c, c.Cust.ID, "email_change", &ne, emailChangeValidFor)
	if err != nil {
		return err
	}
	if sent {
		if err := s.enqueueMail(c, ne, "email_change", c.Cust.Locale, "/my/verify#t="+tok, 0); err != nil {
			return err
		}
	}
	// The same answer whether or not the new address is used elsewhere; the link fails then.
	return c.JSON(202, genericAccepted)
}

func (s *Server) handleCustomerLocale(c *Ctx) error {
	var in struct {
		Locale string `json:"locale"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if in.Locale != "fa" && in.Locale != "en" {
		return badRequest("locale", "fa or en")
	}
	_, err := c.Tx.Exec(c.Context(), `UPDATE customer_accounts SET locale = $2 WHERE id = $1`, c.Cust.ID, in.Locale)
	return err
}

// handleCustomerDeletion schedules deletion after the grace period (settings.deletion_grace_days, default 14). The
// customer can cancel by signing in. Store subscriptions are not cancelled by this (spec §26); the UI says so.
func (s *Server) handleCustomerDeletion(c *Ctx) error {
	var in struct {
		Password string `json:"password"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := s.checkCustomerPassword(c, in.Password); err != nil {
		return err
	}
	ctx := c.Context()
	st, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	due := s.now().AddDate(0, 0, st.DeletionGraceDays)
	tag, err := c.Tx.Exec(ctx, `UPDATE customer_accounts SET status = 'DELETION_REQUESTED', deletion_requested_at = $2,
		deletion_due_at = $3, updated_at = $2 WHERE id = $1 AND status = 'ACTIVE'`, c.Cust.ID, s.now(), due)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return conflict("deletion is already requested")
	}
	if err := s.revokeCustomerSessions(c, c.Cust.ID, c.Cust.SessionID, "deletion requested"); err != nil {
		return err
	}
	if err := s.enqueueMail(c, c.Cust.Email, "deletion_scheduled", c.Cust.Locale, "/my", st.DeletionGraceDays); err != nil {
		return err
	}
	if err := c.Audit("customer.deletion_requested", "customer_account", c.Cust.ID, "deletion requested by the customer",
		nil, map[string]any{"deletion_due_at": due}); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"deletion_due_at": due})
}

func (s *Server) handleCustomerDeletionCancel(c *Ctx) error {
	tag, err := c.Tx.Exec(c.Context(), `UPDATE customer_accounts SET status = 'ACTIVE', deletion_requested_at = NULL,
		deletion_due_at = NULL, updated_at = $2 WHERE id = $1 AND status = 'DELETION_REQUESTED'`, c.Cust.ID, s.now())
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return conflict("no deletion is pending")
	}
	return c.Audit("customer.deletion_cancelled", "customer_account", c.Cust.ID, "deletion cancelled by the customer", nil, nil)
}

// ProcessDeletions anonymises accounts whose grace period ended: the email becomes a placeholder, credentials,
// sessions, tokens and consents' link to a person end; financial facts stay (legal retention; spec §26).
func (s *Server) ProcessDeletions(ctx context.Context) (int, error) {
	n := 0
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		ids, err := collect(ctx, tx, `SELECT id FROM customer_accounts WHERE status = 'DELETION_REQUESTED'
			AND deletion_due_at <= $1 ORDER BY id LIMIT 200 FOR UPDATE SKIP LOCKED`, []any{s.now()}, func(r pgx.Rows) (string, error) {
			var id string
			return id, r.Scan(&id)
		})
		if err != nil {
			return err
		}
		c := &Ctx{Tx: tx, R: (&http.Request{}).WithContext(ctx), RequestID: "job", IP: "local"}
		for _, id := range ids {
			if _, err := tx.Exec(ctx, `UPDATE customer_accounts SET email = 'deleted-' || id::text || '@deleted.invalid',
				password_hash = NULL, status = 'DELETED', deleted_at = $2, updated_at = $2 WHERE id = $1`, id, s.now()); err != nil {
				return err
			}
			if _, err := tx.Exec(ctx, `UPDATE customer_sessions SET revoked_at = $2, revoke_reason = 'account deleted'
				WHERE account_id = $1 AND revoked_at IS NULL`, id, s.now()); err != nil {
				return err
			}
			if _, err := tx.Exec(ctx, `DELETE FROM customer_email_tokens WHERE account_id = $1`, id); err != nil {
				return err
			}
			if err := c.Audit("customer.deleted", "customer_account", id, "grace period ended; account anonymised", nil, nil); err != nil {
				return err
			}
		}
		n = len(ids)
		return nil
	})
	return n, err
}
