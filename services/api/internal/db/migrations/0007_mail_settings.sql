-- Email provider chosen by the super admin (D31). One row. Secrets (SMTP password, Resend API key) are stored only
-- sealed with AES-256-GCM under DATA_ENCRYPTION_KEY; no API returns them. MAIL_MODE=hold in the environment still
-- stops all sending.
CREATE TABLE mail_settings (
  id                  integer PRIMARY KEY CHECK (id = 1),
  provider            text NOT NULL DEFAULT 'hold' CHECK (provider IN ('hold', 'smtp', 'resend')),
  from_address        text NOT NULL DEFAULT '' CHECK (length(from_address) <= 254),
  from_name           text NOT NULL DEFAULT '' CHECK (length(from_name) <= 80),
  smtp_host           text NOT NULL DEFAULT '' CHECK (length(smtp_host) <= 253),
  smtp_port           integer NOT NULL DEFAULT 587 CHECK (smtp_port BETWEEN 1 AND 65535),
  smtp_user           text NOT NULL DEFAULT '' CHECK (length(smtp_user) <= 254),
  smtp_tls            text NOT NULL DEFAULT 'starttls' CHECK (smtp_tls IN ('starttls', 'tls', 'none')),
  smtp_password_enc   bytea NULL,
  resend_key_enc      bytea NULL,
  secrets_changed_at  timestamptz NULL,
  updated_by          uuid NULL REFERENCES staff_users (id),
  updated_at          timestamptz NOT NULL DEFAULT now()
);
INSERT INTO mail_settings (id) VALUES (1);
-- A send the provider refused for good (bad key, unverified domain) is not retried.
ALTER TABLE mail_outbox ADD COLUMN failed_class text NULL;
