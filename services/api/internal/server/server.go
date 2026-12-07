// Package server is the HTTP layer of the API: one route table (method, path, permission, flags) from which the
// middleware enforces authentication, MFA state, CSRF, server-side authorization, recent re-authentication and
// Idempotency-Key handling. The OpenAPI parity test and the per-role authorization tests read the same table.
package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pc30cc/simist/services/api/internal/authz"
	"github.com/pc30cc/simist/services/api/internal/config"
	"github.com/pc30cc/simist/services/api/internal/mail"
	"github.com/pc30cc/simist/services/api/internal/security"
)

// Access says what kind of caller a route accepts.
type Access int

const (
	Public   Access = iota // no session
	Partial                // a session that still needs its MFA step or enrolment
	Full                   // a fully authenticated session (MFA done where the role requires it)
	Internal               // served only on the internal listener (reverse proxy checks), never public
	Customer               // a signed-in customer: app bearer token, or the customer area's cookie (+ CSRF)
)

type Route struct {
	Method     string
	Path       string // Go 1.22 ServeMux pattern path, e.g. /v1/admin/accounts/{id}
	Access     Access
	Perm       authz.Permission // required for Full routes ("" = any fully authenticated user)
	Reauth     bool             // needs a password+TOTP confirmation within the re-auth window
	Idempotent bool             // needs an Idempotency-Key header (financial/entitlement mutations)
	Summary    string
	Handle     func(*Ctx) error
}

type Server struct {
	cfg     config.Config
	pool    *pgxpool.Pool
	log     *slog.Logger
	box     *security.Box
	argon   security.Argon2Params
	now     func() time.Time
	routes  []Route
	limiter *limiter
	mailer  mail.Sender
}

type Option func(*Server)

func WithClock(f func() time.Time) Option       { return func(s *Server) { s.now = f } }
func WithArgon2(p security.Argon2Params) Option { return func(s *Server) { s.argon = p } }
func WithMailer(m mail.Sender) Option           { return func(s *Server) { s.mailer = m } }

func New(cfg config.Config, pool *pgxpool.Pool, log *slog.Logger, opts ...Option) (*Server, error) {
	box, err := security.NewBox(cfg.DataKey)
	if err != nil {
		return nil, err
	}
	s := &Server{cfg: cfg, pool: pool, log: log, box: box, argon: security.DefaultArgon2, now: time.Now,
		limiter: newLimiter(), mailer: mail.Hold{}}
	switch cfg.Mail.Mode {
	case "smtp":
		s.mailer = mail.SMTP{Host: cfg.Mail.Host, Port: cfg.Mail.Port, User: cfg.Mail.User, Password: cfg.Mail.Password,
			From: cfg.Mail.From, TLSMode: cfg.Mail.TLS}
	case "log":
		s.mailer = mail.Log{L: log}
	}
	for _, o := range opts {
		o(s)
	}
	s.routes = s.buildRoutes()
	return s, nil
}

func (s *Server) Routes() []Route { return s.routes }

// Handler builds the mux. Unknown paths get a JSON 404.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	for _, r := range s.routes {
		r := r
		if r.Access == Internal {
			continue
		}
		mux.HandleFunc(r.Method+" "+r.Path, func(w http.ResponseWriter, req *http.Request) { s.serve(r, w, req) })
	}
	mux.HandleFunc("/", func(w http.ResponseWriter, req *http.Request) {
		writeError(w, &APIError{Status: 404, Code: "not_found", Message: "no such endpoint"})
	})
	return s.base(mux)
}

// InternalHandler serves only the Internal routes (the reverse proxy's TLS "ask" check). It listens on a separate
// address that is never published outside the container network.
func (s *Server) InternalHandler() http.Handler {
	mux := http.NewServeMux()
	for _, r := range s.routes {
		r := r
		if r.Access != Internal {
			continue
		}
		mux.HandleFunc(r.Method+" "+r.Path, func(w http.ResponseWriter, req *http.Request) { s.serve(r, w, req) })
	}
	return s.base(mux)
}

// base adds headers and limits that apply to every response.
func (s *Server) base(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Cache-Control", "no-store")
		h.Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'; base-uri 'none'")
		h.Set("Cross-Origin-Resource-Policy", "same-origin")
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		next.ServeHTTP(w, r)
	})
}

// Ctx is what a handler sees.
type Ctx struct {
	W         http.ResponseWriter
	R         *http.Request
	S         *Server
	Tx        pgx.Tx // set for every unsafe method; committed when the handler returns nil
	Q         querier
	User      *Principal
	Session   *sessionRow
	Cust      *CustomerPrincipal
	RequestID string
	IP        string
	IPKey     string // the address used for per-IP rate limits: an IPv6 address counts as its /64
	status    int
	body      []byte
	raw       bool
	idemKey   string
	idemBody  []byte // when set, stored as the idempotent replay instead of body
	onFail    []func()
}

type querier interface {
	Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error)
	Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error)
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
}

func (c *Ctx) Context() context.Context { return c.R.Context() }

// Principal is the authenticated staff or reseller user.
type Principal struct {
	ID          string
	Email       string
	DisplayName string
	Role        authz.Role
	ResellerID  *string
	Locale      string
	TOTPEnabled bool
}

func (s *Server) serve(rt Route, w http.ResponseWriter, r *http.Request) {
	start := s.now()
	c := &Ctx{W: w, R: r, S: s, RequestID: security.RandomToken(9), IP: s.clientIP(r)}
	c.IPKey = limitKey(c.IP)
	w.Header().Set("X-Request-Id", c.RequestID)
	err := s.run(rt, c)
	if err != nil {
		var ae *APIError
		if !errors.As(err, &ae) {
			ae = mapDBError(err)
			if ae == nil {
				s.log.Error("request failed", "route", rt.Method+" "+rt.Path, "request_id", c.RequestID, "err", err)
				ae = &APIError{Status: 500, Code: "internal", Message: "internal error"}
			}
		}
		writeError(w, ae)
		c.status = ae.Status
	} else if !c.raw {
		if c.status == 0 {
			c.status = 204
		}
		if c.body != nil {
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.WriteHeader(c.status)
			w.Write(c.body) //nolint:errcheck
		} else {
			w.WriteHeader(c.status)
		}
	}
	s.log.Info("http", "method", r.Method, "route", rt.Path, "status", c.status,
		"ms", s.now().Sub(start).Milliseconds(), "request_id", c.RequestID)
}

func unsafeMethod(m string) bool { return m != http.MethodGet && m != http.MethodHead }

func (s *Server) run(rt Route, c *Ctx) error {
	ctx := c.R.Context()
	if rt.Access == Internal {
		c.Q = s.pool
		return rt.Handle(c)
	}
	if unsafeMethod(c.R.Method) {
		if err := s.checkOrigin(c.R); err != nil {
			return err
		}
	}
	if rt.Access == Customer {
		viaCookie, err := s.authenticateCustomer(c)
		if err != nil {
			return err
		}
		if viaCookie && unsafeMethod(c.R.Method) {
			tok := c.R.Header.Get("X-CSRF-Token")
			if tok == "" || !security.EqualMAC(tok, s.customerCSRF(c.Cust.rawCookie)) {
				return &APIError{Status: 403, Code: "csrf_failed", Message: "missing or invalid CSRF token"}
			}
		}
	} else if rt.Access != Public {
		if err := s.authenticate(c, rt); err != nil {
			return err
		}
		if unsafeMethod(c.R.Method) {
			tok := c.R.Header.Get("X-CSRF-Token")
			if tok == "" || !security.EqualMAC(tok, s.csrfToken(c.Session.rawID)) {
				return &APIError{Status: 403, Code: "csrf_failed", Message: "missing or invalid CSRF token"}
			}
		}
		if rt.Access == Full && rt.Perm != "" && !authz.Allowed(c.User.Role, rt.Perm) {
			return errForbidden
		}
		if rt.Reauth && !s.recentlyAuthenticated(c.Session) {
			return &APIError{Status: 403, Code: "reauth_required", Message: "confirm your password and code again"}
		}
	}
	if !unsafeMethod(c.R.Method) {
		c.Q = s.pool
		return rt.Handle(c)
	}
	tx, err := s.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return err
	}
	defer tx.Rollback(context.Background()) //nolint:errcheck
	c.Tx = tx
	c.Q = tx
	if rt.Idempotent {
		replayed, err := s.idempotencyBegin(c, rt)
		if err != nil || replayed {
			return err
		}
	}
	if err := rt.Handle(c); err != nil {
		tx.Rollback(context.Background()) //nolint:errcheck
		for _, f := range c.onFail {
			f()
		}
		return err
	}
	if rt.Idempotent {
		if err := s.idempotencyFinish(c); err != nil {
			return err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return err
	}
	return nil
}

// checkOrigin: browsers send Origin on unsafe requests; when present it must be this same host. Sec-Fetch-Site,
// when present, must not be cross-site. This complements the per-session CSRF token and protects the login form.
func (s *Server) checkOrigin(r *http.Request) error {
	if site := r.Header.Get("Sec-Fetch-Site"); site != "" && site != "same-origin" && site != "none" {
		return &APIError{Status: 403, Code: "csrf_failed", Message: "cross-site request refused"}
	}
	o := r.Header.Get("Origin")
	if o == "" {
		return nil
	}
	host := r.Host
	if s.cfg.TrustProxy {
		if fh := r.Header.Get("X-Forwarded-Host"); fh != "" {
			host = fh
		}
	}
	if o == "null" || !strings.EqualFold(strings.TrimPrefix(strings.TrimPrefix(o, "https://"), "http://"), host) {
		return &APIError{Status: 403, Code: "csrf_failed", Message: "origin does not match"}
	}
	return nil
}

func (s *Server) clientIP(r *http.Request) string {
	if s.cfg.TrustProxy {
		if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
			// Our proxy sets the visitor's address as the right-most entry (infrastructure/coolify/Caddyfile). A value
			// that is not an IP address (a header passed through unchecked) is not trusted.
			parts := strings.Split(xff, ",")
			if ip := net.ParseIP(strings.TrimSpace(parts[len(parts)-1])); ip != nil {
				return ip.String()
			}
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

// ---- responses and errors ----

type APIError struct {
	Status  int    `json:"-"`
	Code    string `json:"code"`
	Message string `json:"message"`
	Field   string `json:"field,omitempty"`
}

func (e *APIError) Error() string { return e.Code + ": " + e.Message }

var (
	errNotFound  = &APIError{Status: 404, Code: "not_found", Message: "not found"}
	errForbidden = &APIError{Status: 403, Code: "forbidden", Message: "your role does not allow this"}
	errUnauth    = &APIError{Status: 401, Code: "unauthenticated", Message: "sign in first"}
)

func badRequest(field, msg string) *APIError {
	return &APIError{Status: 422, Code: "validation_failed", Message: msg, Field: field}
}

func conflict(msg string) *APIError { return &APIError{Status: 409, Code: "conflict", Message: msg} }

func writeError(w http.ResponseWriter, e *APIError) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	if e.Status == 429 {
		w.Header().Set("Retry-After", "60")
	}
	w.WriteHeader(e.Status)
	json.NewEncoder(w).Encode(map[string]any{"error": e}) //nolint:errcheck
}

func (c *Ctx) JSON(status int, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	c.status, c.body = status, b
	return nil
}

// Decode reads a JSON body strictly: unknown fields are an error, so a client cannot smuggle fields such as
// account_id or reseller_id that the server derives itself.
func (c *Ctx) Decode(v any) error {
	dec := json.NewDecoder(c.R.Body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		var mbe *http.MaxBytesError
		if errors.As(err, &mbe) {
			return &APIError{Status: 413, Code: "payload_too_large", Message: "request body too large"}
		}
		return badRequest("", fmt.Sprintf("invalid JSON body: %v", err))
	}
	if dec.More() {
		return badRequest("", "one JSON object expected")
	}
	return nil
}

func (c *Ctx) actorID() *string {
	if c.User == nil {
		return nil
	}
	id := c.User.ID
	return &id
}

// limitKey groups IPv6 addresses by /64 (one subscriber usually holds a whole /64, so per-address limits could be
// sidestepped by changing the low bits); IPv4 addresses stay as they are.
func limitKey(ip string) string {
	a := net.ParseIP(ip)
	if a == nil || a.To4() != nil {
		return ip
	}
	return a.Mask(net.CIDRMask(64, 128)).String() + "/64"
}
