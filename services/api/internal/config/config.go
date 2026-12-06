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
		PublicDomain:    strings.ToLower(get("PUBLIC_DOMAIN", "2tell.webyar.app")),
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
