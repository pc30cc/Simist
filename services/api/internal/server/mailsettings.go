package server

import (
	"context"
	"net/mail"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	mailer "github.com/pc30cc/simist/services/api/internal/mail"
)

// Email provider settings (D31): the super admin chooses hold, SMTP or Resend and enters the sender and the secret.
// Secrets are write-only: stored sealed (AES-256-GCM under DATA_ENCRYPTION_KEY, as TOTP secrets), never returned,
// logged, audited or kept in idempotent replies. Precedence: MAIL_MODE=hold in the environment stops everything;
// otherwise a provider chosen here wins; otherwise the environment's sender (MAIL_MODE=smtp/log) is used.

type mailSettings struct {
	Provider       string
	FromAddress    string
	FromName       string
	SMTPHost       string
	SMTPPort       int
	SMTPUser       string
	SMTPTLS        string
	SMTPPassword   []byte // sealed
	ResendKey      []byte // sealed
	SecretsChanged *time.Time
	UpdatedBy      *string
	UpdatedAt      time.Time
}

func (s *Server) loadMailSettings(ctx context.Context, q querier, lock bool) (mailSettings, error) {
	var m mailSettings
	sql := `SELECT provider, from_address, from_name, smtp_host, smtp_port, smtp_user, smtp_tls, smtp_password_enc,
		resend_key_enc, secrets_changed_at, updated_by, updated_at FROM mail_settings WHERE id = 1`
	if lock {
		sql += ` FOR UPDATE`
	}
	err := q.QueryRow(ctx, sql).Scan(&m.Provider, &m.FromAddress, &m.FromName, &m.SMTPHost, &m.SMTPPort, &m.SMTPUser,
		&m.SMTPTLS, &m.SMTPPassword, &m.ResendKey, &m.SecretsChanged, &m.UpdatedBy, &m.UpdatedAt)
	return m, err
}

const (
	adSMTPPassword = "mail-secret:smtp-password"
	adResendKey    = "mail-secret:resend-api-key"
)

// configured: the panel's choice applies once a super admin has saved it (the default row is "not set").
func (m mailSettings) configured() bool { return m.UpdatedBy != nil }

// sender returns the sender to use now and where it came from: env_hold, panel or env.
func (s *Server) sender(ctx context.Context, q querier) (mailer.Sender, string, error) {
	if s.cfg.Mail.Mode == "hold" {
		return mailer.Hold{}, "env_hold", nil
	}
	m, err := s.loadMailSettings(ctx, q, false)
	if err != nil {
		return nil, "", err
	}
	if !m.configured() {
		return s.mailer, "env", nil
	}
	from := (&mail.Address{Name: m.FromName, Address: m.FromAddress})
	switch m.Provider {
	case "resend":
		if m.ResendKey == nil || m.FromAddress == "" {
			return mailer.Hold{}, "panel", nil
		}
		key, err := s.box.Open(m.ResendKey, []byte(adResendKey))
		if err != nil {
			return nil, "", err
		}
		// Resend takes the display name as plain UTF-8 ("Name <address>").
		f := m.FromAddress
		if m.FromName != "" {
			f = m.FromName + " <" + m.FromAddress + ">"
		}
		if s.cfg.Mail.ResendBase != "" {
			return mailer.NewResendAt(s.cfg.Mail.ResendBase, string(key), f), "panel", nil
		}
		return mailer.NewResend(string(key), f), "panel", nil
	case "smtp":
		if m.SMTPHost == "" || m.FromAddress == "" {
			return mailer.Hold{}, "panel", nil
		}
		var pw []byte
		if m.SMTPPassword != nil {
			if pw, err = s.box.Open(m.SMTPPassword, []byte(adSMTPPassword)); err != nil {
				return nil, "", err
			}
		}
		return mailer.SMTP{Host: m.SMTPHost, Port: strconv.Itoa(m.SMTPPort), User: m.SMTPUser, Password: string(pw),
			From: from.String(), TLSMode: m.SMTPTLS}, "panel", nil
	}
	return mailer.Hold{}, "panel", nil
}

type mailSettingsView struct {
	Provider         string     `json:"provider"`
	Configured       bool       `json:"configured"`
	FromAddress      string     `json:"from_address"`
	FromName         string     `json:"from_name"`
	SMTPHost         string     `json:"smtp_host"`
	SMTPPort         int        `json:"smtp_port"`
	SMTPUser         string     `json:"smtp_user"`
	SMTPTLS          string     `json:"smtp_tls"`
	SMTPPasswordSet  bool       `json:"smtp_password_set"`
	ResendKeySet     bool       `json:"resend_api_key_set"`
	SecretsChangedAt *time.Time `json:"secrets_changed_at"`
	UpdatedAt        time.Time  `json:"updated_at"`
	EnvMode          string     `json:"env_mode"`       // MAIL_MODE in the server's environment
	EffectiveSender  string     `json:"effective"`      // hold | smtp | resend | log
	EffectiveSource  string     `json:"effective_from"` // env_hold | panel | env
	Queued           int        `json:"queued"`
	Failed           int        `json:"failed"`
	LastFailureClass *string    `json:"last_failure_class"`
}

func (s *Server) mailView(c *Ctx, q querier) (mailSettingsView, error) {
	ctx := c.Context()
	m, err := s.loadMailSettings(ctx, q, false)
	if err != nil {
		return mailSettingsView{}, err
	}
	snd, src, err := s.sender(ctx, q)
	if err != nil {
		return mailSettingsView{}, err
	}
	v := mailSettingsView{Provider: m.Provider, Configured: m.configured(), FromAddress: m.FromAddress, FromName: m.FromName,
		SMTPHost: m.SMTPHost, SMTPPort: m.SMTPPort, SMTPUser: m.SMTPUser, SMTPTLS: m.SMTPTLS,
		SMTPPasswordSet: m.SMTPPassword != nil, ResendKeySet: m.ResendKey != nil, SecretsChangedAt: m.SecretsChanged,
		UpdatedAt: m.UpdatedAt, EnvMode: s.cfg.Mail.Mode, EffectiveSender: snd.Name(), EffectiveSource: src}
	if err := q.QueryRow(ctx, `SELECT count(*) FILTER (WHERE sent_at IS NULL AND failed_class IS NULL AND attempts < 10),
		count(*) FILTER (WHERE failed_class IS NOT NULL),
		(SELECT failed_class FROM mail_outbox WHERE failed_class IS NOT NULL ORDER BY id DESC LIMIT 1)
		FROM mail_outbox`).Scan(&v.Queued, &v.Failed, &v.LastFailureClass); err != nil {
		return v, err
	}
	return v, nil
}

func (s *Server) handleGetMailSettings(c *Ctx) error {
	v, err := s.mailView(c, c.Q)
	if err != nil {
		return err
	}
	return c.JSON(200, v)
}

type mailSettingsReq struct {
	Provider     string  `json:"provider"`
	FromAddress  string  `json:"from_address"`
	FromName     string  `json:"from_name"`
	SMTPHost     string  `json:"smtp_host"`
	SMTPPort     int     `json:"smtp_port"`
	SMTPUser     string  `json:"smtp_user"`
	SMTPTLS      string  `json:"smtp_tls"`
	SMTPPassword *string `json:"smtp_password"`  // write-only; omitted or empty = unchanged
	ResendAPIKey *string `json:"resend_api_key"` // write-only; omitted or empty = unchanged
	Reason       string  `json:"reason"`
}

func (s *Server) handlePutMailSettings(c *Ctx) error {
	var in mailSettingsReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	in.FromAddress = strings.TrimSpace(in.FromAddress)
	in.FromName = strings.TrimSpace(in.FromName)
	in.SMTPHost = strings.ToLower(strings.TrimSpace(in.SMTPHost))
	in.SMTPUser = strings.TrimSpace(in.SMTPUser)
	if in.SMTPTLS == "" {
		in.SMTPTLS = "starttls"
	}
	if in.SMTPPort == 0 {
		in.SMTPPort = 587
	}
	switch {
	case in.Provider != "hold" && in.Provider != "smtp" && in.Provider != "resend":
		return badRequest("provider", "hold, smtp or resend")
	case in.FromAddress != "" && !validAddress(in.FromAddress):
		return badRequest("from_address", "a sender address such as no-reply@2tell.app")
	case in.Provider != "hold" && in.FromAddress == "":
		return badRequest("from_address", "a sender address is needed to send")
	case utf8.RuneCountInString(in.FromName) > 80 || strings.ContainsAny(in.FromName, "<>\"\r\n"):
		return badRequest("from_name", "up to 80 characters without < > quotes or line breaks")
	case in.SMTPHost != "" && (len(in.SMTPHost) > 253 || !domainRe.MatchString(in.SMTPHost)):
		return badRequest("smtp_host", "a host name such as smtp.example.com")
	case in.Provider == "smtp" && in.SMTPHost == "":
		return badRequest("smtp_host", "the SMTP server's host name")
	case in.SMTPPort < 1 || in.SMTPPort > 65535:
		return badRequest("smtp_port", "1 to 65535")
	case len(in.SMTPUser) > 254 || strings.ContainsAny(in.SMTPUser, "\r\n"):
		return badRequest("smtp_user", "up to 254 characters")
	case in.SMTPTLS != "starttls" && in.SMTPTLS != "tls" && in.SMTPTLS != "none":
		return badRequest("smtp_tls", "starttls, tls or none")
	case in.SMTPTLS == "none" && s.cfg.IsProduction():
		return badRequest("smtp_tls", "an unencrypted connection is refused in production")
	}
	ctx := c.Context()
	before, err := s.loadMailSettings(ctx, c.Tx, true)
	if err != nil {
		return err
	}
	pwEnc, keyEnc := before.SMTPPassword, before.ResendKey
	secretChanged := false
	if in.SMTPPassword != nil && *in.SMTPPassword != "" {
		if len(*in.SMTPPassword) > 512 || strings.ContainsAny(*in.SMTPPassword, "\r\n") {
			return badRequest("smtp_password", "up to 512 characters, one line")
		}
		if pwEnc, err = s.box.Seal([]byte(*in.SMTPPassword), []byte(adSMTPPassword)); err != nil {
			return err
		}
		secretChanged = true
	}
	if in.ResendAPIKey != nil && *in.ResendAPIKey != "" {
		k := strings.TrimSpace(*in.ResendAPIKey)
		if !strings.HasPrefix(k, "re_") || len(k) < 10 || len(k) > 200 || strings.ContainsAny(k, " \t\r\n") {
			return badRequest("resend_api_key", "a Resend API key (it starts with re_)")
		}
		if keyEnc, err = s.box.Seal([]byte(k), []byte(adResendKey)); err != nil {
			return err
		}
		secretChanged = true
	}
	if in.Provider == "resend" && keyEnc == nil {
		return badRequest("resend_api_key", "enter the Resend API key")
	}
	changedAt := before.SecretsChanged
	now := s.now()
	if secretChanged {
		changedAt = &now
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE mail_settings SET provider = $1, from_address = $2, from_name = $3, smtp_host = $4,
		smtp_port = $5, smtp_user = $6, smtp_tls = $7, smtp_password_enc = $8, resend_key_enc = $9, secrets_changed_at = $10,
		updated_by = $11, updated_at = $12 WHERE id = 1`, in.Provider, in.FromAddress, in.FromName, in.SMTPHost, in.SMTPPort,
		in.SMTPUser, in.SMTPTLS, pwEnc, keyEnc, changedAt, c.User.ID, now); err != nil {
		return err
	}
	// The audit entry names the provider and sender and whether a secret changed; never a secret.
	if err := c.Audit("mail.settings", "mail_settings", "1", in.Reason,
		map[string]any{"provider": before.Provider, "from_address": before.FromAddress, "smtp_host": before.SMTPHost},
		map[string]any{"provider": in.Provider, "from_address": in.FromAddress, "smtp_host": in.SMTPHost,
			"secret_changed": secretChanged}); err != nil {
		return err
	}
	v, err := s.mailView(c, c.Tx)
	if err != nil {
		return err
	}
	return c.JSON(200, v)
}

func validAddress(a string) bool {
	p, err := mail.ParseAddress(a)
	return err == nil && p.Address == a && len(a) <= 254
}

func (s *Server) handleRemoveMailSecret(c *Ctx) error {
	var in struct {
		Secret string `json:"secret"` // smtp_password | resend_api_key
		Reason string `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	col := map[string]string{"smtp_password": "smtp_password_enc", "resend_api_key": "resend_key_enc"}[in.Secret]
	if col == "" {
		return badRequest("secret", "smtp_password or resend_api_key")
	}
	ctx := c.Context()
	m, err := s.loadMailSettings(ctx, c.Tx, true)
	if err != nil {
		return err
	}
	provider := m.Provider
	if in.Secret == "resend_api_key" && provider == "resend" {
		provider = "hold" // without its key Resend cannot send; say so plainly instead of failing every message
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE mail_settings SET `+col+` = NULL, provider = $1, secrets_changed_at = $2,
		updated_by = $3, updated_at = $2 WHERE id = 1`, provider, s.now(), c.User.ID); err != nil {
		return err
	}
	if err := c.Audit("mail.secret_removed", "mail_settings", "1", in.Reason, nil,
		map[string]any{"secret": in.Secret, "provider": provider}); err != nil {
		return err
	}
	v, err := s.mailView(c, c.Tx)
	if err != nil {
		return err
	}
	return c.JSON(200, v)
}

// handleTestMail sends one message now, outside the outbox, to an address the super admin types; the answer is the
// outcome class only (sent, held, auth_failed, domain_not_verified, rate_limited, invalid_request, unavailable).
func (s *Server) handleTestMail(c *Ctx) error {
	if !s.limiter.allow("mail-test:"+c.User.ID, 5, 0.5, s.now()) {
		return errRateLimited
	}
	var in struct {
		To string `json:"to"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	to := strings.TrimSpace(in.To)
	if !validAddress(to) {
		return badRequest("to", "an email address")
	}
	ctx := c.Context()
	snd, src, err := s.sender(ctx, c.Tx)
	if err != nil {
		return err
	}
	st, err := s.settings(ctx, c.Tx)
	if err != nil {
		return err
	}
	sctx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	serr := snd.Send(sctx, mailer.Message{ID: "test-" + c.RequestID, To: to,
		Subject: st.AppName + " — test email", Text: "This is a test email from the " + st.AppName + " panel.",
		HTML: "<p>This is a test email from the " + st.AppName + " panel.</p>"})
	class, _ := mailer.Classify(serr)
	if err := c.Audit("mail.test", "mail_settings", "1", "test email", nil,
		map[string]any{"sender": snd.Name(), "source": src, "result": class}); err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"result": class, "sender": snd.Name(), "source": src})
}

// pendingMailSender is used by DeliverMail: nil when mail is on hold (messages wait, attempts are not spent).
func (s *Server) pendingMailSender(ctx context.Context) (mailer.Sender, error) {
	snd, _, err := s.sender(ctx, s.pool)
	if err != nil {
		return nil, err
	}
	if snd.Name() == "hold" {
		return nil, nil
	}
	return snd, nil
}
