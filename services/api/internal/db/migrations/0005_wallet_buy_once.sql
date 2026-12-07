-- A customer's wallet purchase carries a request id chosen by the page; the same id can debit only once, even when
-- the button is pressed twice or the request is retried.
CREATE UNIQUE INDEX wallet_entries_plan_purchase_once ON wallet_entries (wallet_id, reference) WHERE kind = 'plan_purchase';
