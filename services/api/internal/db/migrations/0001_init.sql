-- 0001: accounts, entitlements, admin and reseller schema (ADR-0012).
-- Never stored here (ADMIN_SCOPE §2): pairing keys, PSKs, QR contents, handshake hashes, session keys, link
-- identifiers, SMS, OTPs, contacts, call logs, call audio or phone numbers.

-- Append-only guard used by every immutable fact table below.
CREATE FUNCTION forbid_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'table % is append-only', TG_TABLE_NAME USING ERRCODE = 'insufficient_privilege';
END $$;

CREATE TABLE settings (
  key        text PRIMARY KEY,
  value      jsonb NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid NULL
);

CREATE TABLE resellers (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  legal_name          text NOT NULL CHECK (length(legal_name) BETWEEN 2 AND 200),
  display_name        text NOT NULL CHECK (length(display_name) BETWEEN 2 AND 120),
  city                text NOT NULL DEFAULT '' CHECK (length(city) <= 80),
  contact_email       text NOT NULL DEFAULT '' CHECK (length(contact_email) <= 254),
  status              text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'SUSPENDED', 'CLOSED')),
  referral_code       text NOT NULL UNIQUE CHECK (referral_code ~ '^[A-Z0-9]{4,16}$'),
  commission_rate_bps integer NULL CHECK (commission_rate_bps BETWEEN 0 AND 10000),
  notes               text NOT NULL DEFAULT '' CHECK (length(notes) <= 2000),
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE staff_users (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email               text NOT NULL CHECK (length(email) BETWEEN 3 AND 254),
  display_name        text NOT NULL CHECK (length(display_name) BETWEEN 1 AND 120),
  role                text NOT NULL CHECK (role IN ('support_readonly', 'support_license_limited', 'finance',
                        'release_manager', 'super_admin', 'reseller_owner', 'reseller_staff')),
  reseller_id         uuid NULL REFERENCES resellers (id),
  status              text NOT NULL DEFAULT 'INVITED' CHECK (status IN ('INVITED', 'ACTIVE', 'DISABLED')),
  password_hash       text NULL,
  totp_secret_enc     bytea NULL,
  totp_enabled        boolean NOT NULL DEFAULT false,
  totp_last_step      bigint NOT NULL DEFAULT 0,
  failed_logins       integer NOT NULL DEFAULT 0,
  locked_until        timestamptz NULL,
  locale              text NOT NULL DEFAULT 'fa' CHECK (locale IN ('fa', 'en')),
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  password_changed_at timestamptz NULL,
  last_login_at       timestamptz NULL,
  CHECK ((role IN ('reseller_owner', 'reseller_staff')) = (reseller_id IS NOT NULL))
);
CREATE UNIQUE INDEX staff_users_email_key ON staff_users (lower(email));
CREATE INDEX staff_users_reseller_idx ON staff_users (reseller_id);

CREATE TABLE staff_invites (
  token_hash bytea PRIMARY KEY,
  user_id    uuid NOT NULL REFERENCES staff_users (id),
  created_by uuid NULL REFERENCES staff_users (id),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  used_at    timestamptz NULL
);
CREATE INDEX staff_invites_user_idx ON staff_invites (user_id);

CREATE TABLE staff_recovery_codes (
  id        bigserial PRIMARY KEY,
  user_id   uuid NOT NULL REFERENCES staff_users (id),
  code_hash bytea NOT NULL,
  used_at   timestamptz NULL
);
CREATE INDEX staff_recovery_codes_user_idx ON staff_recovery_codes (user_id);

CREATE TABLE staff_sessions (
  id_hash      bytea PRIMARY KEY,
  user_id      uuid NOT NULL REFERENCES staff_users (id),
  state        text NOT NULL CHECK (state IN ('MFA_PENDING', 'MFA_ENROLL', 'ACTIVE')),
  created_at   timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  expires_at   timestamptz NOT NULL,
  reauth_at    timestamptz NULL,
  ip           text NOT NULL DEFAULT '',
  user_agent   text NOT NULL DEFAULT '',
  revoked_at   timestamptz NULL
);
CREATE INDEX staff_sessions_user_idx ON staff_sessions (user_id);

-- Customer accounts: commercial identity only (who controls the account). No phone number field exists.
CREATE TABLE customer_accounts (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email       text NOT NULL CHECK (length(email) BETWEEN 3 AND 254),
  locale      text NOT NULL DEFAULT 'fa' CHECK (locale IN ('fa', 'en')),
  status      text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'DELETION_REQUESTED', 'DELETED')),
  created_via text NOT NULL CHECK (created_via IN ('admin', 'reseller', 'app')),
  created_by  uuid NULL REFERENCES staff_users (id),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX customer_accounts_email_key ON customer_accounts (lower(email));
CREATE INDEX customer_accounts_created_idx ON customer_accounts (created_at DESC);

-- First-touch attribution: one reseller per account, fixed window (settings.attribution_window_days at creation).
CREATE TABLE referral_attributions (
  account_id     uuid PRIMARY KEY REFERENCES customer_accounts (id),
  reseller_id    uuid NOT NULL REFERENCES resellers (id),
  source         text NOT NULL CHECK (source IN ('referral_code', 'reseller_registered')),
  consent_shown  boolean NOT NULL,
  attributed_at  timestamptz NOT NULL DEFAULT now(),
  window_ends_at timestamptz NOT NULL,
  recorded_by    uuid NULL REFERENCES staff_users (id)
);
CREATE INDEX referral_attributions_reseller_idx ON referral_attributions (reseller_id, attributed_at DESC);
CREATE TRIGGER referral_attributions_append_only BEFORE UPDATE OR DELETE ON referral_attributions
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

CREATE TABLE products (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  sku           text NOT NULL UNIQUE CHECK (sku ~ '^[a-z0-9][a-z0-9._-]{2,63}$'),
  name_fa       text NOT NULL CHECK (length(name_fa) BETWEEN 1 AND 120),
  name_en       text NOT NULL CHECK (length(name_en) BETWEEN 1 AND 120),
  kind          text NOT NULL CHECK (kind IN ('subscription', 'term_pass', 'lifetime')),
  duration_days integer NULL CHECK (duration_days BETWEEN 1 AND 3660),
  active        boolean NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CHECK ((kind = 'lifetime') = (duration_days IS NULL))
);

-- Draft prices only: no payment provider is connected (D24 item 5).
CREATE TABLE product_prices (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id   uuid NOT NULL REFERENCES products (id),
  region       text NOT NULL CHECK (region ~ '^[A-Z]{2}$'),
  currency     text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  amount_minor bigint NOT NULL CHECK (amount_minor >= 0),
  status       text NOT NULL DEFAULT 'DRAFT' CHECK (status = 'DRAFT'),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (product_id, region, currency)
);

-- Immutable financial facts. provider 'manual' = recorded by finance; no store or payment provider exists yet.
CREATE TABLE purchases (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id   uuid NOT NULL REFERENCES customer_accounts (id),
  product_id   uuid NOT NULL REFERENCES products (id),
  provider     text NOT NULL CHECK (provider IN ('manual')),
  environment  text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  external_ref text NOT NULL CHECK (length(external_ref) BETWEEN 1 AND 120),
  amount_minor bigint NOT NULL CHECK (amount_minor > 0),
  currency     text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  occurred_at  timestamptz NOT NULL,
  received_at  timestamptz NOT NULL DEFAULT now(),
  recorded_by  uuid NOT NULL REFERENCES staff_users (id),
  reason       text NOT NULL,
  UNIQUE (provider, environment, external_ref)
);
CREATE INDEX purchases_account_idx ON purchases (account_id);
CREATE TRIGGER purchases_append_only BEFORE UPDATE OR DELETE ON purchases
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

CREATE TABLE refunds (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  purchase_id  uuid NOT NULL REFERENCES purchases (id),
  amount_minor bigint NOT NULL CHECK (amount_minor > 0),
  external_ref text NOT NULL CHECK (length(external_ref) BETWEEN 1 AND 120),
  occurred_at  timestamptz NOT NULL,
  recorded_at  timestamptz NOT NULL DEFAULT now(),
  recorded_by  uuid NOT NULL REFERENCES staff_users (id),
  reason       text NOT NULL,
  UNIQUE (purchase_id, external_ref)
);
CREATE TRIGGER refunds_append_only BEFORE UPDATE OR DELETE ON refunds
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- Grants are append-only; a revocation is a separate fact. Manual grants are explicit adjustments.
CREATE TABLE entitlement_grants (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id  uuid NOT NULL REFERENCES customer_accounts (id),
  product_id  uuid NULL REFERENCES products (id),
  source      text NOT NULL CHECK (source IN ('purchase', 'manual_adjustment')),
  purchase_id uuid NULL UNIQUE REFERENCES purchases (id),
  starts_at   timestamptz NOT NULL,
  ends_at     timestamptz NULL,
  reason      text NOT NULL,
  created_by  uuid NOT NULL REFERENCES staff_users (id),
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK ((source = 'purchase') = (purchase_id IS NOT NULL)),
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE INDEX entitlement_grants_account_idx ON entitlement_grants (account_id);
CREATE TRIGGER entitlement_grants_append_only BEFORE UPDATE OR DELETE ON entitlement_grants
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

CREATE TABLE entitlement_revocations (
  grant_id   uuid PRIMARY KEY REFERENCES entitlement_grants (id),
  refund_id  uuid NULL REFERENCES refunds (id),
  reason     text NOT NULL,
  revoked_by uuid NOT NULL REFERENCES staff_users (id),
  revoked_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER entitlement_revocations_append_only BEFORE UPDATE OR DELETE ON entitlement_revocations
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- Licence seat assignment with sanitized compatibility facts only. No key, fingerprint, PSK, QR content or link
-- identifier: the server cannot join, impersonate, open, end or revoke a local session (ADR-0012).
CREATE TABLE device_pairs (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id            uuid NOT NULL REFERENCES customer_accounts (id),
  gateway_os            text NOT NULL CHECK (gateway_os ~ '^Android [0-9]{1,2}(\.[0-9]{1,2})?$'),
  gateway_app_version   text NOT NULL CHECK (gateway_app_version ~ '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,4}$'),
  companion_os          text NOT NULL CHECK (companion_os ~ '^iOS [0-9]{1,2}(\.[0-9]{1,2}){0,2}$'),
  companion_app_version text NOT NULL CHECK (companion_app_version ~ '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,4}$'),
  compatibility         text NOT NULL CHECK (compatibility IN ('COMPATIBLE', 'LIMITED', 'UNSUPPORTED', 'UNKNOWN')),
  assigned_at           timestamptz NOT NULL DEFAULT now(),
  released_at           timestamptz NULL,
  released_by           uuid NULL REFERENCES staff_users (id),
  release_reason        text NULL
);
CREATE INDEX device_pairs_account_idx ON device_pairs (account_id);

CREATE TABLE support_cases (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  number      bigserial UNIQUE,
  account_id  uuid NULL REFERENCES customer_accounts (id),
  subject     text NOT NULL CHECK (length(subject) BETWEEN 3 AND 200),
  category    text NOT NULL CHECK (category IN ('os_restriction', 'permission', 'transport', 'billing',
                'product_defect', 'other')),
  status      text NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'WAITING', 'RESOLVED', 'CLOSED')),
  priority    text NOT NULL DEFAULT 'normal' CHECK (priority IN ('low', 'normal', 'high')),
  created_by  uuid NOT NULL REFERENCES staff_users (id),
  assigned_to uuid NULL REFERENCES staff_users (id),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX support_cases_status_idx ON support_cases (status, updated_at DESC);

CREATE TABLE support_notes (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id    uuid NOT NULL REFERENCES support_cases (id),
  author_id  uuid NOT NULL REFERENCES staff_users (id),
  body       text NOT NULL CHECK (length(body) BETWEEN 1 AND 4000),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX support_notes_case_idx ON support_notes (case_id, created_at);
CREATE TRIGGER support_notes_append_only BEFORE UPDATE OR DELETE ON support_notes
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- Reviewed diagnostics: allowlisted keys only (internal/diag); never communication data.
CREATE TABLE support_diagnostics (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id     uuid NOT NULL REFERENCES support_cases (id),
  data        jsonb NOT NULL,
  reviewed_by uuid NOT NULL REFERENCES staff_users (id),
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER support_diagnostics_append_only BEFORE UPDATE OR DELETE ON support_diagnostics
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

CREATE TABLE releases (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind       text NOT NULL CHECK (kind IN ('app_android', 'app_ios', 'compatibility')),
  version    text NOT NULL CHECK (version ~ '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,4}$'),
  min_os     text NOT NULL DEFAULT '' CHECK (length(min_os) <= 40),
  status     text NOT NULL DEFAULT 'DRAFT' CHECK (status IN ('DRAFT', 'APPROVED', 'PUBLISHED', 'WITHDRAWN')),
  notes_fa   text NOT NULL DEFAULT '' CHECK (length(notes_fa) <= 4000),
  notes_en   text NOT NULL DEFAULT '' CHECK (length(notes_en) <= 4000),
  created_by uuid NOT NULL REFERENCES staff_users (id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (kind, version)
);

CREATE TABLE payout_requests (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reseller_id    uuid NOT NULL REFERENCES resellers (id),
  status         text NOT NULL DEFAULT 'REQUESTED' CHECK (status IN ('REQUESTED', 'APPROVED', 'PAID', 'REJECTED')),
  amount_minor   bigint NOT NULL CHECK (amount_minor > 0),
  currency       text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  requested_by   uuid NOT NULL REFERENCES staff_users (id),
  requested_at   timestamptz NOT NULL DEFAULT now(),
  decided_by     uuid NULL REFERENCES staff_users (id),
  decided_at     timestamptz NULL,
  paid_reference text NULL CHECK (paid_reference IS NULL OR length(paid_reference) BETWEEN 1 AND 120),
  paid_at        timestamptz NULL,
  note           text NOT NULL DEFAULT ''
);
CREATE INDEX payout_requests_reseller_idx ON payout_requests (reseller_id, requested_at DESC);
-- At most one open payout per reseller and currency.
CREATE UNIQUE INDEX payout_requests_open_key ON payout_requests (reseller_id, currency)
  WHERE status IN ('REQUESTED', 'APPROVED');

-- Commission ledger: amounts are immutable facts; state is a projection whose every change is an event.
CREATE TABLE commission_entries (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reseller_id      uuid NOT NULL REFERENCES resellers (id),
  account_id       uuid NOT NULL REFERENCES customer_accounts (id),
  purchase_id      uuid NOT NULL REFERENCES purchases (id),
  refund_id        uuid NULL REFERENCES refunds (id),
  adjusts_entry_id uuid NULL REFERENCES commission_entries (id),
  kind             text NOT NULL CHECK (kind IN ('sale', 'refund_adjustment')),
  environment      text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  base_minor       bigint NOT NULL,
  rate_bps         integer NOT NULL CHECK (rate_bps BETWEEN 0 AND 10000),
  amount_minor     bigint NOT NULL,
  currency         text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  state            text NOT NULL DEFAULT 'PENDING' CHECK (state IN ('PENDING', 'ELIGIBLE', 'APPROVED', 'PAYABLE',
                     'PAID', 'REVERSED')),
  eligible_after   timestamptz NOT NULL,
  payout_id        uuid NULL REFERENCES payout_requests (id),
  created_at       timestamptz NOT NULL DEFAULT now(),
  state_changed_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((kind = 'sale') = (refund_id IS NULL)),
  CHECK ((kind = 'sale') = (adjusts_entry_id IS NULL)),
  CHECK ((kind = 'sale' AND amount_minor >= 0) OR (kind = 'refund_adjustment' AND amount_minor <= 0))
);
CREATE UNIQUE INDEX commission_entries_sale_key ON commission_entries (purchase_id) WHERE kind = 'sale';
CREATE UNIQUE INDEX commission_entries_refund_key ON commission_entries (refund_id) WHERE refund_id IS NOT NULL;
CREATE INDEX commission_entries_reseller_idx ON commission_entries (reseller_id, state, created_at DESC);

-- Only the state projection columns of a commission entry may change.
CREATE FUNCTION commission_entries_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'commission_entries rows are never deleted' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF (NEW.id, NEW.reseller_id, NEW.account_id, NEW.purchase_id, NEW.refund_id, NEW.adjusts_entry_id, NEW.kind,
      NEW.environment, NEW.base_minor, NEW.rate_bps, NEW.amount_minor, NEW.currency, NEW.eligible_after,
      NEW.created_at)
     IS DISTINCT FROM
     (OLD.id, OLD.reseller_id, OLD.account_id, OLD.purchase_id, OLD.refund_id, OLD.adjusts_entry_id, OLD.kind,
      OLD.environment, OLD.base_minor, OLD.rate_bps, OLD.amount_minor, OLD.currency, OLD.eligible_after,
      OLD.created_at) THEN
    RAISE EXCEPTION 'commission amounts are immutable; add an adjustment entry' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER commission_entries_guard BEFORE UPDATE OR DELETE ON commission_entries
  FOR EACH ROW EXECUTE FUNCTION commission_entries_guard();

CREATE TABLE commission_events (
  id         bigserial PRIMARY KEY,
  entry_id   uuid NOT NULL REFERENCES commission_entries (id),
  from_state text NULL,
  to_state   text NOT NULL,
  actor_id   uuid NULL REFERENCES staff_users (id),
  reason     text NOT NULL,
  at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX commission_events_entry_idx ON commission_events (entry_id, id);
CREATE TRIGGER commission_events_append_only BEFORE UPDATE OR DELETE ON commission_events
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

CREATE TABLE idempotency_keys (
  actor_id     uuid NOT NULL,
  key          text NOT NULL CHECK (length(key) BETWEEN 8 AND 128),
  route        text NOT NULL,
  request_hash bytea NOT NULL,
  status_code  integer NULL,
  response     bytea NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (actor_id, key)
);
CREATE INDEX idempotency_keys_created_idx ON idempotency_keys (created_at);

-- Tamper-evident audit chain: hash = SHA-256(prev_hash || canonical entry). Append-only.
CREATE TABLE audit_events (
  id          bigserial PRIMARY KEY,
  at          timestamptz NOT NULL,
  actor_id    uuid NULL,
  actor_role  text NOT NULL,
  action      text NOT NULL,
  target_type text NOT NULL,
  target_id   text NOT NULL,
  reason      text NOT NULL,
  before      jsonb NULL,
  after       jsonb NULL,
  request_id  text NOT NULL,
  ip          text NOT NULL,
  prev_hash   bytea NOT NULL,
  hash        bytea NOT NULL UNIQUE
);
CREATE INDEX audit_events_target_idx ON audit_events (target_type, target_id, id DESC);
CREATE INDEX audit_events_actor_idx ON audit_events (actor_id, id DESC);
CREATE TRIGGER audit_events_append_only BEFORE UPDATE OR DELETE ON audit_events
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- TRUNCATE bypasses row triggers; block it on every immutable table.
CREATE FUNCTION forbid_truncate() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'table % cannot be truncated', TG_TABLE_NAME USING ERRCODE = 'insufficient_privilege';
END $$;
CREATE TRIGGER audit_events_no_truncate BEFORE TRUNCATE ON audit_events EXECUTE FUNCTION forbid_truncate();
CREATE TRIGGER purchases_no_truncate BEFORE TRUNCATE ON purchases EXECUTE FUNCTION forbid_truncate();
CREATE TRIGGER refunds_no_truncate BEFORE TRUNCATE ON refunds EXECUTE FUNCTION forbid_truncate();
CREATE TRIGGER commission_events_no_truncate BEFORE TRUNCATE ON commission_events EXECUTE FUNCTION forbid_truncate();
CREATE TRIGGER commission_entries_no_truncate BEFORE TRUNCATE ON commission_entries EXECUTE FUNCTION forbid_truncate();
CREATE TRIGGER entitlement_grants_no_truncate BEFORE TRUNCATE ON entitlement_grants EXECUTE FUNCTION forbid_truncate();
