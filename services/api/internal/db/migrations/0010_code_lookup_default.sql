-- Review N3: rows written without lookup_v (a binary from before 0009, e.g. during a rollback or while an old
-- container still runs next to a new one) use the old lookup key, so they must be tagged version 1 and re-hashed on
-- the next start. The current API sets lookup_v = 2 explicitly when it issues codes.
ALTER TABLE activation_codes ALTER COLUMN lookup_v SET DEFAULT 1;
