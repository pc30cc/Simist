-- Owner decision 2026-12-07: amounts are in toman (IRT, whole units) or US dollars (USD, cents); the rial is not used
-- anywhere. Rows written in IRR (synthetic data, local databases) become IRT: amount / 10, rounded to the nearest
-- toman. The owner's server had no money rows when this ran. Append-only tables are converted with their guard
-- triggers off for this statement only; nothing else changes in them.
ALTER TABLE wallet_entries DISABLE TRIGGER wallet_entries_append_only;
ALTER TABLE package_orders DISABLE TRIGGER package_orders_append_only;
ALTER TABLE gifts DISABLE TRIGGER gifts_append_only;
ALTER TABLE purchases DISABLE TRIGGER purchases_append_only;
ALTER TABLE refunds DISABLE TRIGGER refunds_append_only;
ALTER TABLE price_history DISABLE TRIGGER price_history_append_only;
ALTER TABLE commission_entries DISABLE TRIGGER USER;

UPDATE product_prices SET amount_minor = round(amount_minor / 10.0), currency = 'IRT' WHERE currency = 'IRR';
UPDATE price_history SET amount_minor = round(amount_minor / 10.0), currency = 'IRT' WHERE currency = 'IRR';
UPDATE purchases SET amount_minor = greatest(1, round(amount_minor / 10.0)), currency = 'IRT' WHERE currency = 'IRR';
UPDATE refunds r SET amount_minor = greatest(1, round(r.amount_minor / 10.0))
  FROM purchases p WHERE p.id = r.purchase_id AND p.currency = 'IRT';
UPDATE commission_entries SET base_minor = round(base_minor / 10.0), amount_minor = round(amount_minor / 10.0),
  currency = 'IRT' WHERE currency = 'IRR';
UPDATE payout_requests SET amount_minor = greatest(1, round(amount_minor / 10.0)), currency = 'IRT' WHERE currency = 'IRR';
UPDATE discount_codes SET amount_minor = greatest(1, round(amount_minor / 10.0)), currency = 'IRT' WHERE currency = 'IRR';
UPDATE wallets SET balance_minor = round(balance_minor / 10.0), credit_limit_minor = round(credit_limit_minor / 10.0),
  currency = 'IRT' WHERE currency = 'IRR';
UPDATE wallet_entries e SET amount_minor = round(e.amount_minor / 10.0), balance_after = round(e.balance_after / 10.0)
  FROM wallets w WHERE w.id = e.wallet_id AND w.currency = 'IRT';
UPDATE wallet_topup_requests SET amount_minor = greatest(1, round(amount_minor / 10.0)), currency = 'IRT' WHERE currency = 'IRR';
UPDATE reseller_packages SET price_minor = greatest(1, round(price_minor / 10.0)), currency = 'IRT' WHERE currency = 'IRR';
UPDATE package_orders SET price_minor = round(price_minor / 10.0), currency = 'IRT' WHERE currency = 'IRR';
UPDATE activation_codes SET unit_price_minor = round(unit_price_minor / 10.0), currency = 'IRT' WHERE currency = 'IRR';
UPDATE gifts SET amount_minor = greatest(1, round(amount_minor / 10.0)), currency = 'IRT' WHERE currency = 'IRR';
UPDATE settings SET value = '"IRT"' WHERE key = 'default_currency' AND value = '"IRR"';

ALTER TABLE wallet_entries ENABLE TRIGGER wallet_entries_append_only;
ALTER TABLE package_orders ENABLE TRIGGER package_orders_append_only;
ALTER TABLE gifts ENABLE TRIGGER gifts_append_only;
ALTER TABLE purchases ENABLE TRIGGER purchases_append_only;
ALTER TABLE refunds ENABLE TRIGGER refunds_append_only;
ALTER TABLE price_history ENABLE TRIGGER price_history_append_only;
ALTER TABLE commission_entries ENABLE TRIGGER USER;

-- A package has its toman price (price_minor, currency IRT) and, optionally, a dollar price.
ALTER TABLE reseller_packages ADD COLUMN price_usd_minor bigint NULL CHECK (price_usd_minor > 0 AND price_usd_minor <= 1000000000000000);
