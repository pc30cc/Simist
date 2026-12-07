-- Package purchases used to keep their reply (with the plain activation codes) as the idempotent replay copy for up
-- to 7 days. The reply is now stored without codes; drop any copy written before (codes stay sealed in their table).
DELETE FROM idempotency_keys WHERE route = 'POST /v1/portal/packages/{id}/buy';
