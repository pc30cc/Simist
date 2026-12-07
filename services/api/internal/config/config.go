// Package config reads the API's configuration from the environment.
//
// Brand and domain (APP_NAME, PUBLIC_DOMAIN) are only the defaults: a super_admin can override both at run time in
// the settings screen (stored in the settings table), so changing them needs no rebuild (owner decision D24 item 3).
package config

import (
	"encoding/base64"
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"
)

type Config struct {
	Env             string // development | test | production
	ListenAddr      string
	DatabaseURL     string
	DBMaxConns      int32
	AppName         string
	PublicDomain    string
	CookieSecure    bool
	TrustProxy      bool // X-Forwarded-For / X-Forwarded-Proto set by our own reverse proxy only
	DataKey         []byte
	SessionKey      []byte
	SessionIdle     time.Duration
	SessionAbsolute time.Duration
	ReauthWindow    time.Duration
	InternalAddr    string // listener for the reverse proxy's TLS ask; never published
	Mail            MailConfig
}

// MailConfig is the environment's mail setting (the fallback; D31). MAIL_MODE: "hold" (send nothing, whatever the
// panel says: the owner's pause and the production default), "panel" (use the super admin's Email settings), "smtp"
// (MAIL_SMTP_* variables, unless the panel chose a provider) or "log" (development only: prints messages, links
// included, to the log).
type MailConfig struct {
	Mode       string
	ResendBase string // RESEND_API_BASE: a fake provider for tests; refused in production
	Host       string
	Port       string
	User       string
	Password   string
	From       string
	TLS        string
}

// CustomerCookieName: the customer area's own host-only cookie, separate from the panel's.
func (c Config) CustomerCookieName() string {
	if c.CookieSecure {
		return "__Host-customer_session"
	}
	return "customer_session"
}

func (c Config) IsProduction() bool { return c.Env == "production" }

// CookieName is host-only. With Secure cookies the __Host- prefix forbids a Domain attribute and requires Path=/,
// so a cookie can never be scoped to a parent domain (for example webyar.app).
func (c Config) CookieName() string {
	if c.CookieSecure {
		return "__Host-panel_session"
	}
	return "panel_session"
}

func Load() (Config, error) {
	c := Config{
		Env:             get("APP_ENV", "development"),
		ListenAddr:      get("LISTEN_ADDR", ":8080"),
		DatabaseURL:     os.Getenv("DATABASE_URL"),
		AppName:         get("APP_NAME", "2Tell"),
		PublicDomain:    strings.ToLower(get("PUBLIC_DOMAIN", "2tell.app")),
		CookieSecure:    getBool("COOKIE_SECURE", true),
		TrustProxy:      getBool("TRUST_PROXY", false),
		SessionIdle:     getDur("SESSION_IDLE", 30*time.Minute),
		SessionAbsolute: getDur("SESSION_ABSOLUTE", 12*time.Hour),
		ReauthWindow:    getDur("REAUTH_WINDOW", 10*time.Minute),
		InternalAddr:    get("INTERNAL_LISTEN_ADDR", ":8081"),
	}
	n, err := strconv.Atoi(get("DB_MAX_CONNS", "10"))
	if err != nil || n < 1 || n > 200 {
		return c, errors.New("DB_MAX_CONNS must be 1..200")
	}
	c.DBMaxConns = int32(n)
	switch c.Env {
	case "development", "test", "production":
	default:
		return c, fmt.Errorf("APP_ENV must be development, test or production, got %q", c.Env)
	}
	if c.DatabaseURL == "" {
		return c, errors.New("DATABASE_URL is required")
	}
	if c.DataKey, err = key("DATA_ENCRYPTION_KEY"); err != nil {
		return c, err
	}
	if c.SessionKey, err = key("SESSION_SECRET"); err != nil {
		return c, err
	}
	c.Mail = MailConfig{Mode: get("MAIL_MODE", map[bool]string{true: "hold", false: "log"}[c.Env == "production"]),
		Host: os.Getenv("MAIL_SMTP_HOST"), Port: get("MAIL_SMTP_PORT", "587"), User: os.Getenv("MAIL_SMTP_USER"),
		Password: os.Getenv("MAIL_SMTP_PASSWORD"), From: os.Getenv("MAIL_FROM"), TLS: get("MAIL_SMTP_TLS", "starttls"),
		ResendBase: os.Getenv("RESEND_API_BASE")}
	if c.Mail.ResendBase != "" && c.IsProduction() {
		return c, errors.New("RESEND_API_BASE (a test provider) is refused in production")
	}
	switch c.Mail.Mode {
	case "hold": // stops all sending, whatever the panel's Email settings say
	case "panel": // no provider in the environment: the super admin's Email settings decide
	case "log":
		if c.IsProduction() {
			return c, errors.New("MAIL_MODE=log prints sign-in links to the log and is refused in production")
		}
	case "smtp":
		if c.Mail.Host == "" || c.Mail.From == "" {
			return c, errors.New("MAIL_MODE=smtp needs MAIL_SMTP_HOST and MAIL_FROM")
		}
		if c.Mail.TLS != "starttls" && c.Mail.TLS != "tls" && c.Mail.TLS != "none" {
			return c, errors.New("MAIL_SMTP_TLS must be starttls, tls or none")
		}
		if c.Mail.TLS == "none" && c.IsProduction() {
			return c, errors.New("MAIL_SMTP_TLS=none is refused in production")
		}
	default:
		return c, fmt.Errorf("MAIL_MODE must be panel, smtp, log or hold, got %q", c.Mail.Mode)
	}
	if c.IsProduction() && !c.CookieSecure {
		return c, errors.New("COOKIE_SECURE=false is not allowed in production")
	}
	return c, nil
}

// key reads a base64 value of exactly 32 bytes (generate with: openssl rand -base64 32).
func key(name string) ([]byte, error) {
	v := os.Getenv(name)
	if v == "" {
		return nil, fmt.Errorf("%s is required (32 random bytes, base64; e.g. openssl rand -base64 32)", name)
	}
	b, err := base64.StdEncoding.DecodeString(v)
	if err != nil || len(b) != 32 {
		return nil, fmt.Errorf("%s must be 32 bytes in standard base64", name)
	}
	return b, nil
}

func get(k, def string) string {
	if v := strings.TrimSpace(os.Getenv(k)); v != "" {
		return v
	}
	return def
}

func getBool(k string, def bool) bool {
	v := os.Getenv(k)
	if v == "" {
		return def
	}
	b, err := strconv.ParseBool(v)
	if err != nil {
		return def
	}
	return b
}

func getDur(k string, def time.Duration) time.Duration {
	v := os.Getenv(k)
	if v == "" {
		return def
	}
	d, err := time.ParseDuration(v)
	if err != nil || d <= 0 {
		return def
	}
	return d
}
