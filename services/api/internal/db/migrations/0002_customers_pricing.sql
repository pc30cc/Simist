-- 0002: customer sign-in (D24 item 9), mail outbox, pricing (draft/approved prices, history, trials, discount codes).
-- Still never stored: phone numbers, SMS, contacts, call data, pairing keys or link identifiers.

-- ---------- customer credentials and lifecycle ----------
ALTER TABLE customer_accounts
  ADD COLUMN password_hash         text NULL,
  ADD COLUMN email_verified_at     timestamptz NULL,
  ADD COLUMN failed_logins         integer NOT NULL DEFAULT 0,
  ADD COLUMN locked_until          timestamptz NULL,
  ADD COLUMN deletion_requested_at timestamptz NULL,
  ADD COLUMN deletion_due_at       timestamptz NULL,
  ADD COLUMN deleted_at            timestamptz NULL;

-- Single-use, expiring tokens sent by email; only a SHA-256 verifier is stored.
CREATE TABLE customer_email_tokens (
  token_hash bytea PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES customer_accounts (id),
  purpose    text NOT NULL CHECK (purpose IN ('verify', 'reset', 'email_change')),
  new_email  text NULL CHECK (new_email IS NULL OR length(new_email) BETWEEN 3 AND 254),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  used_at    timestamptz NULL,
  CHECK ((purpose = 'email_change') = (new_email IS NOT NULL))
);
CREATE INDEX customer_email_tokens_account_idx ON customer_email_tokens (account_id, purpose, created_at DESC);

-- One row per sign-in. Web: a cookie id. App: a short-lived access token and a rotating refresh token, bound to a
-- random installation id chosen by the app (never derived from hardware).
CREATE TABLE customer_sessions (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id        uuid NOT NULL REFERENCES customer_accounts (id),
  kind              text NOT NULL CHECK (kind IN ('web', 'app')),
  installation_id   uuid NULL,
  web_hash          bytea NULL UNIQUE,
  access_hash       bytea NULL UNIQUE,
  access_expires_at timestamptz NULL,
  refresh_hash      bytea NULL UNIQUE,
  created_at        timestamptz NOT NULL DEFAULT now(),
  last_seen_at      timestamptz NOT NULL DEFAULT now(),
  expires_at        timestamptz NOT NULL,
  revoked_at        timestamptz NULL,
  revoke_reason     text NULL,
  user_agent        text NOT NULL DEFAULT '',
  CHECK ((kind = 'app') = (installation_id IS NOT NULL))
);
CREATE INDEX customer_sessions_account_idx ON customer_sessions (account_id);

-- Refresh tokens already rotated away. Presenting one again means a copy exists: the whole session is revoked.
CREATE TABLE customer_refresh_used (
  token_hash bytea PRIMARY KEY,
  session_id uuid NOT NULL REFERENCES customer_sessions (id),
  used_at    timestamptz NOT NULL DEFAULT now()
);

-- Consent records (terms, privacy): append-only.
CREATE TABLE customer_consents (
  id          bigserial PRIMARY KEY,
  account_id  uuid NOT NULL REFERENCES customer_accounts (id),
  document    text NOT NULL CHECK (document IN ('terms', 'privacy')),
  version     text NOT NULL CHECK (version ~ '^[0-9A-Za-z._-]{1,32}$'),
  accepted_at timestamptz NOT NULL DEFAULT now(),
  ip          text NOT NULL DEFAULT ''
);
CREATE INDEX customer_consents_account_idx ON customer_consents (account_id, document, accepted_at DESC);
CREATE TRIGGER customer_consents_append_only BEFORE UPDATE OR DELETE ON customer_consents
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- ---------- mail: transactional outbox (written in the request transaction, sent by a worker) ----------
CREATE TABLE mail_outbox (
  id              bigserial PRIMARY KEY,
  to_addr         text NOT NULL,
  template        text NOT NULL,
  subject         text NOT NULL,
  text_body       text NOT NULL,
  html_body       text NOT NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  attempts        integer NOT NULL DEFAULT 0,
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  sent_at         timestamptz NULL,
  last_error      text NULL
);
CREATE INDEX mail_outbox_due_idx ON mail_outbox (next_attempt_at) WHERE sent_at IS NULL;

-- ---------- attribution sources ----------
ALTER TABLE referral_attributions DROP CONSTRAINT referral_attributions_source_check;
ALTER TABLE referral_attributions ADD CONSTRAINT referral_attributions_source_check
  CHECK (source IN ('referral_code', 'reseller_registered', 'discount_code'));

-- ---------- pricing ----------
ALTER TABLE product_prices DROP CONSTRAINT product_prices_status_check;
ALTER TABLE product_prices ADD CONSTRAINT product_prices_status_check CHECK (status IN ('DRAFT', 'APPROVED'));
ALTER TABLE product_prices
  ADD COLUMN approved_by uuid NULL REFERENCES staff_users (id),
  ADD COLUMN approved_at timestamptz NULL;

-- Every price change or approval, append-only.
CREATE TABLE price_history (
  id           bigserial PRIMARY KEY,
  product_id   uuid NOT NULL REFERENCES products (id),
  region       text NOT NULL,
  currency     text NOT NULL,
  amount_minor bigint NOT NULL,
  status       text NOT NULL,
  changed_by   uuid NOT NULL REFERENCES staff_users (id),
  reason       text NOT NULL,
  at           timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX price_history_product_idx ON price_history (product_id, at DESC);
CREATE TRIGGER price_history_append_only BEFORE UPDATE OR DELETE ON price_history
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

CREATE TABLE trial_rules (
  product_id  uuid PRIMARY KEY REFERENCES products (id),
  days        integer NOT NULL CHECK (days BETWEEN 1 AND 90),
  eligibility text NOT NULL DEFAULT 'new_accounts' CHECK (eligibility IN ('new_accounts')),
  active      boolean NOT NULL DEFAULT true,
  updated_at  timestamptz NOT NULL DEFAULT now(),
  updated_by  uuid NOT NULL REFERENCES staff_users (id)
);

CREATE TABLE discount_codes (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code            text NOT NULL UNIQUE CHECK (code ~ '^[A-Z0-9]{4,24}$'),
  kind            text NOT NULL CHECK (kind IN ('percent', 'amount')),
  percent_bps     integer NULL CHECK (percent_bps BETWEEN 1 AND 10000),
  amount_minor    bigint NULL CHECK (amount_minor > 0),
  currency        text NULL CHECK (currency ~ '^[A-Z]{3}$'),
  product_id      uuid NULL REFERENCES products (id),
  reseller_id     uuid NULL REFERENCES resellers (id),
  valid_from      timestamptz NOT NULL DEFAULT now(),
  valid_until     timestamptz NULL,
  max_redemptions integer NULL CHECK (max_redemptions > 0),
  redemptions     integer NOT NULL DEFAULT 0 CHECK (redemptions >= 0),
  active          boolean NOT NULL DEFAULT true,
  created_by      uuid NOT NULL REFERENCES staff_users (id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  CHECK ((kind = 'percent') = (percent_bps IS NOT NULL)),
  CHECK ((kind = 'amount') = (amount_minor IS NOT NULL AND currency IS NOT NULL)),
  CHECK (valid_until IS NULL OR valid_until > valid_from),
  CHECK (max_redemptions IS NULL OR redemptions <= max_redemptions)
);

ALTER TABLE purchases ADD COLUMN discount_code_id uuid NULL REFERENCES discount_codes (id);
-- purchases are append-only by trigger; the new column is set only at insert.
