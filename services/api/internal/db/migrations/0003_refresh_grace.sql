-- 0003: a short grace window for the immediately previous refresh token (lost refresh answers, HTTP retries).
ALTER TABLE customer_refresh_used
  ADD COLUMN grace_until timestamptz NULL,
  ADD COLUMN grace_used  boolean NOT NULL DEFAULT false;
CREATE INDEX customer_refresh_used_session_idx ON customer_refresh_used (session_id, used_at DESC);
