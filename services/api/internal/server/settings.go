package server

import (
	"context"
	"encoding/json"
	"errors"
	"net/mail"
	"regexp"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// Branding is what every page and message uses for the product name and the public host. Defaults come from
// APP_NAME and PUBLIC_DOMAIN; a super_admin can override both here without a rebuild (D24 item 3).
type Branding struct {
	AppName      string `json:"app_name"`
	PublicDomain string `json:"public_domain"`
	SupportEmail string `json:"support_email"`
}

// Settings are the owner's business settings. Commission rate and base have no approved value: nil/empty means
// "not decided by the owner" and no commission is computed (spec §28: 20 % was only an earlier suggestion).
type Settings struct {
	Branding
	AttributionWindowDays int               `json:"attribution_window_days"`
	CommissionHoldDays    int               `json:"commission_hold_days"`
	CommissionRateBps     *int              `json:"commission_rate_bps"`
	CommissionBase        string            `json:"commission_base"`
	DefaultCurrency       string            `json:"default_currency"`
	RequireMFA            bool              `json:"require_mfa"`
	DeletionGraceDays     int               `json:"deletion_grace_days"`
	CodeValidityDays      int               `json:"code_validity_days"` // unused activation codes expire after this
	TermsVersion          string            `json:"terms_version"`
	PrivacyVersion        string            `json:"privacy_version"`
	Sources               map[string]string `json:"sources"` // key -> "default" | "settings"
}

func (s *Server) defaults() Settings {
	return Settings{
		Branding:              Branding{AppName: s.cfg.AppName, PublicDomain: s.cfg.PublicDomain, SupportEmail: ""},
		AttributionWindowDays: 30,
		CommissionHoldDays:    14,
		CommissionRateBps:     nil,
		CommissionBase:        "",
		DefaultCurrency:       "IRR",
		RequireMFA:            false,
		DeletionGraceDays:     14,
		CodeValidityDays:      365,
		TermsVersion:          "draft-1",
		PrivacyVersion:        "draft-1",
	}
}

var settingKeys = []string{"app_name", "public_domain", "support_email", "attribution_window_days",
	"commission_hold_days", "commission_rate_bps", "commission_base", "default_currency", "require_mfa",
	"deletion_grace_days", "code_validity_days", "terms_version", "privacy_version"}

func (s *Server) settings(ctx context.Context, q querier) (Settings, error) {
	st := s.defaults()
	st.Sources = map[string]string{}
	for _, k := range settingKeys {
		st.Sources[k] = "default"
	}
	rows, err := q.Query(ctx, `SELECT key, value FROM settings`)
	if err != nil {
		return st, err
	}
	defer rows.Close()
	for rows.Next() {
		var k string
		var v []byte
		if err := rows.Scan(&k, &v); err != nil {
			return st, err
		}
		var target any
		switch k {
		case "app_name":
			target = &st.AppName
		case "public_domain":
			target = &st.PublicDomain
		case "support_email":
			target = &st.SupportEmail
		case "attribution_window_days":
			target = &st.AttributionWindowDays
		case "commission_hold_days":
			target = &st.CommissionHoldDays
		case "commission_rate_bps":
			target = &st.CommissionRateBps
		case "commission_base":
			target = &st.CommissionBase
		case "default_currency":
			target = &st.DefaultCurrency
		case "require_mfa":
			target = &st.RequireMFA
		case "deletion_grace_days":
			target = &st.DeletionGraceDays
		case "code_validity_days":
			target = &st.CodeValidityDays
		case "terms_version":
			target = &st.TermsVersion
		case "privacy_version":
			target = &st.PrivacyVersion
		default:
			continue
		}
		if err := json.Unmarshal(v, target); err != nil {
			return st, err
		}
		st.Sources[k] = "settings"
	}
	return st, rows.Err()
}

func (s *Server) branding(ctx context.Context, q querier) (Branding, error) {
	st, err := s.settings(ctx, q)
	return st.Branding, err
}

func (s *Server) handlePublicBranding(c *Ctx) error {
	b, err := s.branding(c.Context(), c.Q)
	if err != nil {
		return err
	}
	return c.JSON(200, b)
}

func (s *Server) handlePublicLegal(c *Ctx) error {
	st, err := s.settings(c.Context(), c.Q)
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"terms_version": st.TermsVersion, "privacy_version": st.PrivacyVersion,
		"deletion_grace_days": st.DeletionGraceDays, "attribution_window_days": st.AttributionWindowDays})
}

func (s *Server) handleGetSettings(c *Ctx) error {
	st, err := s.settings(c.Context(), c.Q)
	if err != nil {
		return err
	}
	return c.JSON(200, st)
}

var domainRe = regexp.MustCompile(`^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$`)

// settingsPatch: a field left out is unchanged. commission_rate_bps uses json.RawMessage so that an explicit null
// ("not decided") can be told apart from "not sent".
type settingsPatch struct {
	AppName               *string         `json:"app_name"`
	PublicDomain          *string         `json:"public_domain"`
	SupportEmail          *string         `json:"support_email"`
	AttributionWindowDays *int            `json:"attribution_window_days"`
	CommissionHoldDays    *int            `json:"commission_hold_days"`
	CommissionRateBps     json.RawMessage `json:"commission_rate_bps"`
	CommissionBase        *string         `json:"commission_base"`
	DefaultCurrency       *string         `json:"default_currency"`
	RequireMFA            *bool           `json:"require_mfa"`
	DeletionGraceDays     *int            `json:"deletion_grace_days"`
	CodeValidityDays      *int            `json:"code_validity_days"`
	TermsVersion          *string         `json:"terms_version"`
	PrivacyVersion        *string         `json:"privacy_version"`
	Reason                string          `json:"reason"`
}

func (s *Server) handlePatchSettings(c *Ctx) error {
	var in settingsPatch
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	ctx := c.Context()
	before, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	changes := map[string]any{}
	if in.AppName != nil {
		v := strings.TrimSpace(*in.AppName)
		if n := utf8.RuneCountInString(v); n < 1 || n > 40 || strings.ContainsAny(v, "<>\"'`\r\n") {
			return badRequest("app_name", "app name must be 1 to 40 characters without < > quotes or line breaks")
		}
		changes["app_name"] = v
	}
	if in.PublicDomain != nil {
		v := strings.ToLower(strings.TrimSpace(*in.PublicDomain))
		if len(v) > 253 || !domainRe.MatchString(v) {
			return badRequest("public_domain", "enter a host name such as panel.example.com (no https://, no path)")
		}
		changes["public_domain"] = v
	}
	if in.SupportEmail != nil {
		v := strings.TrimSpace(*in.SupportEmail)
		if v != "" {
			if a, err := mail.ParseAddress(v); err != nil || a.Address != v || len(v) > 254 {
				return badRequest("support_email", "enter a valid email address or leave it empty")
			}
		}
		changes["support_email"] = v
	}
	if in.AttributionWindowDays != nil {
		if *in.AttributionWindowDays < 1 || *in.AttributionWindowDays > 3650 {
			return badRequest("attribution_window_days", "1 to 3650 days")
		}
		changes["attribution_window_days"] = *in.AttributionWindowDays
	}
	if in.CommissionHoldDays != nil {
		if *in.CommissionHoldDays < 0 || *in.CommissionHoldDays > 365 {
			return badRequest("commission_hold_days", "0 to 365 days")
		}
		changes["commission_hold_days"] = *in.CommissionHoldDays
	}
	if in.CommissionRateBps != nil {
		var v *int
		if err := json.Unmarshal(in.CommissionRateBps, &v); err != nil || (v != nil && (*v < 0 || *v > 10000)) {
			return badRequest("commission_rate_bps", "a whole number of basis points 0..10000, or null (not decided)")
		}
		changes["commission_rate_bps"] = v
	}
	if in.CommissionBase != nil {
		v := strings.TrimSpace(*in.CommissionBase)
		if utf8.RuneCountInString(v) > 500 {
			return badRequest("commission_base", "at most 500 characters")
		}
		changes["commission_base"] = v
	}
	if in.DefaultCurrency != nil {
		v := strings.ToUpper(strings.TrimSpace(*in.DefaultCurrency))
		if !regexp.MustCompile(`^[A-Z]{3}$`).MatchString(v) {
			return badRequest("default_currency", "an ISO 4217 code such as IRR or USD")
		}
		changes["default_currency"] = v
	}
	if in.RequireMFA != nil {
		changes["require_mfa"] = *in.RequireMFA
	}
	if in.DeletionGraceDays != nil {
		if *in.DeletionGraceDays < 0 || *in.DeletionGraceDays > 90 {
			return badRequest("deletion_grace_days", "0 to 90 days")
		}
		changes["deletion_grace_days"] = *in.DeletionGraceDays
	}
	if in.CodeValidityDays != nil {
		if *in.CodeValidityDays < 1 || *in.CodeValidityDays > 3650 {
			return badRequest("code_validity_days", "1 to 3650 days")
		}
		changes["code_validity_days"] = *in.CodeValidityDays
	}
	for k, v := range map[string]*string{"terms_version": in.TermsVersion, "privacy_version": in.PrivacyVersion} {
		if v != nil {
			if !regexp.MustCompile(`^[0-9A-Za-z._-]{1,32}$`).MatchString(*v) {
				return badRequest(k, "a version label of 1 to 32 letters, digits, dots, dashes or underscores")
			}
			changes[k] = *v
		}
	}
	if len(changes) == 0 {
		return badRequest("", "nothing to change")
	}
	for k, v := range changes {
		b, err := json.Marshal(v)
		if err != nil {
			return err
		}
		if _, err := c.Tx.Exec(ctx, `INSERT INTO settings (key, value, updated_at, updated_by) VALUES ($1, $2, now(), $3)
			ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now(), updated_by = EXCLUDED.updated_by`,
			k, b, c.User.ID); err != nil {
			return err
		}
	}
	after, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	if err := c.Audit("settings.update", "settings", "global", in.Reason, pick(before, changes), pick(after, changes)); err != nil {
		return err
	}
	return c.JSON(200, after)
}

// pick returns only the changed keys of st, for a compact before/after in the audit entry.
func pick(st Settings, keys map[string]any) map[string]any {
	b, _ := json.Marshal(st)
	var all map[string]any
	json.Unmarshal(b, &all) //nolint:errcheck
	out := map[string]any{}
	for k := range keys {
		out[k] = all[k]
	}
	return out
}

// handleTLSAsk answers the reverse proxy's on-demand TLS question: a certificate is obtained only for the
// configured public domain (the current setting or the PUBLIC_DOMAIN default), never for arbitrary names.
func (s *Server) handleTLSAsk(c *Ctx) error {
	d := strings.ToLower(strings.TrimSpace(c.R.URL.Query().Get("domain")))
	b, err := s.branding(c.Context(), c.Q)
	if err != nil {
		return err
	}
	if d != "" && (d == b.PublicDomain || d == s.cfg.PublicDomain) {
		return c.JSON(200, map[string]bool{"allowed": true})
	}
	return errNotFound
}

var _ = errors.New
var _ = pgx.ErrNoRows
