-- Activation codes are looked up by an HMAC under a key derived from DATA_ENCRYPTION_KEY (lookup version 2) instead
-- of SESSION_SECRET (version 1), so rotating the session secret leaves sold codes working (review B3). Rows of
-- version 1 are re-hashed at start-up by the API (it holds both keys); the database cannot compute the HMAC itself.
ALTER TABLE activation_codes ADD COLUMN lookup_v smallint NOT NULL DEFAULT 1 CHECK (lookup_v IN (1, 2));
ALTER TABLE activation_codes ALTER COLUMN lookup_v SET DEFAULT 2;
-- Only toman and dollars exist (owner decision 2026-12-07); the API refuses others, the database now too.
ALTER TABLE wallets ADD CONSTRAINT wallets_currency_known CHECK (currency IN ('IRT', 'USD'));
ALTER TABLE product_prices ADD CONSTRAINT product_prices_currency_known CHECK (currency IN ('IRT', 'USD'));
ALTER TABLE reseller_packages ADD CONSTRAINT reseller_packages_currency_known CHECK (currency IN ('IRT', 'USD'));
