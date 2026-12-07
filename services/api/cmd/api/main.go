// Command api is the admin and reseller API (Go modular monolith, PostgreSQL). Subcommands:
//
//	api serve           run the HTTP API (migrates first unless MIGRATE_ON_START=false)
//	api migrate         apply pending migrations and exit
//	api create-admin    create a super_admin and print a one-time set-password link
//	api verify-audit    recompute the audit hash chain
//	api openapi         print the OpenAPI contract
//	api seed-synthetic  fill an empty non-production database with synthetic data (example.test only)
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/audit"
	"github.com/pc30cc/simist/services/api/internal/config"
	"github.com/pc30cc/simist/services/api/internal/db"
	"github.com/pc30cc/simist/services/api/internal/security"
	"github.com/pc30cc/simist/services/api/internal/seed"
	"github.com/pc30cc/simist/services/api/internal/server"
)

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	cmd := "serve"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	if cmd == "openapi" { // print the contract generated from the route table (needs no database)
		s, err := server.New(config.Config{DataKey: make([]byte, 32), SessionKey: make([]byte, 32)}, nil, log)
		exitOn(err)
		fmt.Print(s.OpenAPI())
		return
	}
	if cmd == "healthcheck" { // for the container HEALTHCHECK (the image has no shell or curl)
		os.Exit(healthcheck())
	}
	cfg, err := config.Load()
	if err != nil {
		fmt.Fprintln(os.Stderr, "config:", err)
		os.Exit(2)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	pool, err := db.Open(ctx, cfg.DatabaseURL, cfg.DBMaxConns)
	if err != nil {
		fmt.Fprintln(os.Stderr, "database:", err)
		os.Exit(1)
	}
	defer pool.Close()
	switch cmd {
	case "migrate":
		applied, err := db.Migrate(ctx, pool)
		exitOn(err)
		fmt.Printf("applied %d migration(s): %s\n", len(applied), strings.Join(applied, ", "))
	case "serve":
		if os.Getenv("MIGRATE_ON_START") != "false" {
			applied, err := db.Migrate(ctx, pool)
			exitOn(err)
			log.Info("migrations", "applied", applied)
		}
		s, err := server.New(cfg, pool, log)
		exitOn(err)
		if n, err := s.RehashCodes(ctx); err != nil {
			exitOn(err)
		} else if n > 0 {
			log.Info("activation codes re-hashed to the data-key lookup", "codes", n)
		}
		exitOn(serve(ctx, cfg, s, log))
	case "create-admin":
		fs := flag.NewFlagSet("create-admin", flag.ExitOnError)
		email := fs.String("email", "", "email of the first super_admin")
		name := fs.String("name", "", "display name")
		fs.Parse(os.Args[2:]) //nolint:errcheck
		exitOn(createAdmin(ctx, cfg, pool, *email, *name))
	case "verify-audit":
		res, err := audit.Verify(ctx, pool)
		exitOn(err)
		fmt.Printf("checked %d entries, ok=%v\n", res.Checked, res.OK)
		if !res.OK {
			fmt.Printf("broken at id %d: %s\n", *res.BrokenAt, res.Detail)
			os.Exit(1)
		}
	case "seed-synthetic":
		if cfg.IsProduction() {
			fmt.Fprintln(os.Stderr, "refused: seed-synthetic never runs with APP_ENV=production")
			os.Exit(4)
		}
		fs := flag.NewFlagSet("seed-synthetic", flag.ExitOnError)
		out := fs.String("out", "", "write the synthetic logins (emails, password, TOTP secrets) to this JSON file")
		fs.Parse(os.Args[2:]) //nolint:errcheck
		if _, err := db.Migrate(ctx, pool); err != nil {
			exitOn(err)
		}
		exitOn(seed.Run(ctx, cfg, pool, log, *out))
	default:
		fmt.Fprintln(os.Stderr, "usage: api [serve|migrate|create-admin|verify-audit|seed-synthetic|healthcheck]")
		os.Exit(2)
	}
}

func exitOn(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func serve(ctx context.Context, cfg config.Config, s *server.Server, log *slog.Logger) error {
	srv := &http.Server{Addr: cfg.ListenAddr, Handler: s.Handler(), ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout: 30 * time.Second, WriteTimeout: 60 * time.Second, IdleTimeout: 120 * time.Second,
		MaxHeaderBytes: 64 << 10}
	internal := &http.Server{Addr: cfg.InternalAddr, Handler: s.InternalHandler(), ReadHeaderTimeout: 5 * time.Second}
	errc := make(chan error, 2)
	go func() { errc <- srv.ListenAndServe() }()
	go func() { errc <- internal.ListenAndServe() }()
	go jobs(ctx, s, log)
	log.Info("listening", "addr", cfg.ListenAddr, "internal", cfg.InternalAddr, "env", cfg.Env)
	select {
	case err := <-errc:
		if !errors.Is(err, http.ErrServerClosed) {
			return err
		}
	case <-ctx.Done():
	}
	sctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	internal.Shutdown(sctx) //nolint:errcheck
	return srv.Shutdown(sctx)
}

// jobs: hold periods ending (PENDING -> ELIGIBLE) and expiry of short-lived rows. Bounded, once a minute.
func jobs(ctx context.Context, s *server.Server, log *slog.Logger) {
	t := time.NewTicker(time.Minute)
	defer t.Stop()
	m := time.NewTicker(10 * time.Second)
	defer m.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-m.C:
			mctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
			if n, err := s.DeliverMail(mctx); err != nil {
				log.Error("mail delivery", "err", err)
			} else if n > 0 {
				log.Info("mail sent", "count", n)
			}
			cancel()
		case <-t.C:
			jctx, cancel := context.WithTimeout(ctx, 30*time.Second)
			if n, err := s.PromoteEligible(jctx); err != nil {
				log.Error("promote eligible", "err", err)
			} else if n > 0 {
				log.Info("commission entries eligible", "count", n)
			}
			if n, err := s.ProcessDeletions(jctx); err != nil {
				log.Error("customer deletions", "err", err)
			} else if n > 0 {
				log.Info("customer accounts deleted after grace period", "count", n)
			}
			if err := s.Cleanup(jctx); err != nil {
				log.Error("cleanup", "err", err)
			}
			cancel()
		}
	}
}

func healthcheck() int {
	addr := os.Getenv("LISTEN_ADDR")
	if addr == "" {
		addr = ":8080"
	}
	if strings.HasPrefix(addr, ":") {
		addr = "127.0.0.1" + addr
	}
	cl := &http.Client{Timeout: 3 * time.Second}
	resp, err := cl.Get("http://" + addr + "/health/ready")
	if err != nil {
		return 1
	}
	resp.Body.Close()
	if resp.StatusCode != 200 {
		return 1
	}
	return 0
}

// createAdmin creates the first (or another) super_admin from the server's shell. The person sets the password
// through the printed one-time link and sets up two-step verification at the first sign-in.
func createAdmin(ctx context.Context, cfg config.Config, pool interface {
	Begin(context.Context) (pgx.Tx, error)
}, email, name string) error {
	email = strings.ToLower(strings.TrimSpace(email))
	if email == "" || name == "" {
		return errors.New("--email and --name are required")
	}
	tok := security.RandomToken(32)
	tx, err := pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	var id string
	if err := tx.QueryRow(ctx, `INSERT INTO staff_users (email, display_name, role) VALUES ($1,$2,'super_admin') RETURNING id`,
		email, name).Scan(&id); err != nil {
		return fmt.Errorf("create user (does the email exist already?): %w", err)
	}
	if _, err := tx.Exec(ctx, `INSERT INTO staff_invites (token_hash, user_id, expires_at) VALUES ($1,$2,$3)`,
		security.HashToken(tok), id, time.Now().Add(72*time.Hour)); err != nil {
		return err
	}
	if err := audit.Write(ctx, tx, audit.Entry{ActorRole: "cli", Action: "staff.create", TargetType: "staff_user",
		TargetID: id, Reason: "create-admin command on the server", After: map[string]string{"email": email,
			"role": "super_admin"}, RequestID: "cli", IP: "local"}); err != nil {
		return err
	}
	domain := cfg.PublicDomain
	var v []byte
	if err := tx.QueryRow(ctx, `SELECT value FROM settings WHERE key = 'public_domain'`).Scan(&v); err == nil {
		domain = strings.Trim(string(v), `"`)
	}
	if err := tx.Commit(ctx); err != nil {
		return err
	}
	fmt.Printf("super_admin created: %s\nOne-time link (valid 72 hours; open it in a browser, do not share it):\nhttps://%s/invite#t=%s\n",
		email, domain, tok)
	return nil
}
