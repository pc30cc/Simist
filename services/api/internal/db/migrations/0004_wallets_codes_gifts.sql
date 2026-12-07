-- Prepaid reseller model (owner decision 2026-12-07): resellers keep a wallet, buy packages of activation codes
-- with it (on credit only up to a limit an admin sets), and hand the codes to customers, who redeem them on the
-- website. Customers have wallets too (admin top-ups and gifts) and can buy a plan with the balance on the website.
-- Nothing is sold inside the apps. No money moves through this system: a top-up records a transfer a person made.

-- ---------- wallets ----------
CREATE TABLE wallets (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reseller_id        uuid NULL REFERENCES resellers (id),
  account_id         uuid NULL REFERENCES customer_accounts (id),
  currency           text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  balance_minor      bigint NOT NULL DEFAULT 0,
  -- How far below zero a reseller may go when buying packages; 0 = no credit (the default). Customers never.
  credit_limit_minor bigint NOT NULL DEFAULT 0 CHECK (credit_limit_minor >= 0 AND credit_limit_minor <= 1000000000000000),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CHECK ((reseller_id IS NULL) <> (account_id IS NULL)),
  CHECK (account_id IS NULL OR (credit_limit_minor = 0 AND balance_minor >= 0)),
  UNIQUE (reseller_id, currency),
  UNIQUE (account_id, currency)
);

-- Every balance change, append-only; balance_after makes the history checkable row by row.
CREATE TABLE wallet_entries (
  id            bigserial PRIMARY KEY,
  wallet_id     uuid NOT NULL REFERENCES wallets (id),
  amount_minor  bigint NOT NULL CHECK (amount_minor <> 0),
  balance_after bigint NOT NULL,
  kind          text NOT NULL CHECK (kind IN ('admin_credit', 'admin_debit', 'topup', 'gift', 'package_purchase',
                  'code_refund', 'plan_purchase')),
  reference     text NOT NULL DEFAULT '' CHECK (length(reference) <= 120),
  reason        text NOT NULL CHECK (length(reason) BETWEEN 1 AND 500),
  ref_id        uuid NULL,
  created_by    uuid NULL REFERENCES staff_users (id), -- NULL when the customer acted on the website
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX wallet_entries_wallet_idx ON wallet_entries (wallet_id, id DESC);
CREATE TRIGGER wallet_entries_append_only BEFORE UPDATE OR DELETE ON wallet_entries
  FOR EACH ROW EXECUTE FUNCTION forbid_change();
CREATE TRIGGER wallet_entries_no_truncate BEFORE TRUNCATE ON wallet_entries EXECUTE FUNCTION forbid_truncate();

-- A reseller reports a transfer (card to card, bank); finance checks it and approves or rejects.
CREATE TABLE wallet_topup_requests (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reseller_id     uuid NOT NULL REFERENCES resellers (id),
  amount_minor    bigint NOT NULL CHECK (amount_minor > 0 AND amount_minor <= 1000000000000000),
  currency        text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  reference       text NOT NULL CHECK (length(reference) BETWEEN 1 AND 120),
  note            text NOT NULL DEFAULT '' CHECK (length(note) <= 500),
  status          text NOT NULL DEFAULT 'REQUESTED' CHECK (status IN ('REQUESTED', 'APPROVED', 'REJECTED')),
  requested_by    uuid NOT NULL REFERENCES staff_users (id),
  requested_at    timestamptz NOT NULL DEFAULT now(),
  decided_by      uuid NULL REFERENCES staff_users (id),
  decided_at      timestamptz NULL,
  decision_reason text NULL,
  CHECK ((status = 'REQUESTED') = (decided_at IS NULL))
);
CREATE INDEX wallet_topup_requests_open_idx ON wallet_topup_requests (requested_at) WHERE status = 'REQUESTED';

-- ---------- packages and activation codes ----------
CREATE TABLE reseller_packages (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name_fa     text NOT NULL CHECK (length(name_fa) BETWEEN 1 AND 120),
  name_en     text NOT NULL CHECK (length(name_en) BETWEEN 1 AND 120),
  product_id  uuid NOT NULL REFERENCES products (id),
  code_count  integer NOT NULL CHECK (code_count BETWEEN 1 AND 500),
  price_minor bigint NOT NULL CHECK (price_minor > 0 AND price_minor <= 1000000000000000),
  currency    text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  active      boolean NOT NULL DEFAULT true,
  created_by  uuid NOT NULL REFERENCES staff_users (id),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

-- One row per package bought (or codes given as a gift); the price is copied at the time of the order.
CREATE TABLE package_orders (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reseller_id uuid NOT NULL REFERENCES resellers (id),
  package_id  uuid NULL REFERENCES reseller_packages (id),
  product_id  uuid NOT NULL REFERENCES products (id),
  code_count  integer NOT NULL CHECK (code_count BETWEEN 1 AND 500),
  price_minor bigint NOT NULL CHECK (price_minor >= 0),
  currency    text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  source      text NOT NULL CHECK (source IN ('purchase', 'gift')),
  created_by  uuid NOT NULL REFERENCES staff_users (id),
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK ((source = 'purchase') = (package_id IS NOT NULL AND price_minor > 0))
);
CREATE INDEX package_orders_reseller_idx ON package_orders (reseller_id, created_at DESC);
CREATE TRIGGER package_orders_append_only BEFORE UPDATE OR DELETE ON package_orders
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- Single-use codes. The code is looked up by an HMAC (code_hash) and kept sealed (AES-GCM) only so that the
-- owning reseller can see and print it again; it is never shown to admins and never logged.
CREATE TABLE activation_codes (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id         uuid NOT NULL REFERENCES package_orders (id),
  reseller_id      uuid NOT NULL REFERENCES resellers (id),
  product_id       uuid NOT NULL REFERENCES products (id),
  code_hash        text NOT NULL UNIQUE,
  code_sealed      bytea NOT NULL,
  code_last4       text NOT NULL CHECK (code_last4 ~ '^[A-Z0-9]{4}$'),
  unit_price_minor bigint NOT NULL CHECK (unit_price_minor >= 0),
  currency         text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  status           text NOT NULL DEFAULT 'AVAILABLE' CHECK (status IN ('AVAILABLE', 'REDEEMED', 'REFUNDED')),
  expires_at       timestamptz NOT NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  redeemed_by      uuid NULL REFERENCES customer_accounts (id),
  redeemed_at      timestamptz NULL,
  grant_id         uuid NULL REFERENCES entitlement_grants (id),
  refunded_at      timestamptz NULL,
  refunded_by      uuid NULL REFERENCES staff_users (id),
  CHECK ((status = 'REDEEMED') = (redeemed_at IS NOT NULL AND redeemed_by IS NOT NULL AND grant_id IS NOT NULL)),
  CHECK ((status = 'REFUNDED') = (refunded_at IS NOT NULL AND refunded_by IS NOT NULL))
);
CREATE INDEX activation_codes_reseller_idx ON activation_codes (reseller_id, status, created_at DESC);

-- ---------- gifts ----------
CREATE TABLE gifts (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  target       text NOT NULL CHECK (target IN ('customer', 'all_customers', 'reseller', 'all_resellers')),
  target_id    uuid NULL,
  kind         text NOT NULL CHECK (kind IN ('credit', 'plan', 'codes')),
  amount_minor bigint NULL CHECK (amount_minor > 0),
  currency     text NULL CHECK (currency ~ '^[A-Z]{3}$'),
  product_id   uuid NULL REFERENCES products (id),
  days         integer NULL CHECK (days BETWEEN 1 AND 3660),
  code_count   integer NULL CHECK (code_count BETWEEN 1 AND 100),
  recipients   integer NOT NULL CHECK (recipients >= 0),
  reason       text NOT NULL CHECK (length(reason) BETWEEN 3 AND 500),
  created_by   uuid NOT NULL REFERENCES staff_users (id),
  created_at   timestamptz NOT NULL DEFAULT now(),
  CHECK ((target IN ('customer', 'reseller')) = (target_id IS NOT NULL)),
  CHECK ((kind = 'credit') = (amount_minor IS NOT NULL AND currency IS NOT NULL)),
  CHECK ((kind = 'plan') = (product_id IS NOT NULL AND days IS NOT NULL AND code_count IS NULL)),
  CHECK ((kind = 'codes') = (product_id IS NOT NULL AND code_count IS NOT NULL AND days IS NULL)),
  CHECK (kind <> 'plan' OR target IN ('customer', 'all_customers')),
  CHECK (kind <> 'codes' OR target IN ('reseller', 'all_resellers'))
);
CREATE TRIGGER gifts_append_only BEFORE UPDATE OR DELETE ON gifts FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- ---------- entitlement sources ----------
-- A grant may now come from a redeemed code, a wallet purchase on the website or a gift. Website actions have no
-- staff author, so created_by becomes optional (it stays set for every staff action).
ALTER TABLE entitlement_grants DROP CONSTRAINT entitlement_grants_source_check;
ALTER TABLE entitlement_grants ADD CONSTRAINT entitlement_grants_source_check
  CHECK (source IN ('purchase', 'manual_adjustment', 'activation_code', 'wallet', 'gift'));
ALTER TABLE entitlement_grants ALTER COLUMN created_by DROP NOT NULL;
ALTER TABLE entitlement_grants ADD CONSTRAINT entitlement_grants_author_check
  CHECK (created_by IS NOT NULL OR source IN ('activation_code', 'wallet'));
