-- atlas:import ../public.sql

-- NOTE: the API sets the acting user once per transaction:
--   SET LOCAL app.user_id = '<users.id>';
-- ledger/audit/status-event triggers read it from here. NULL when unset.
CREATE OR REPLACE FUNCTION current_actor_id()
RETURNS bigint AS $$
  SELECT nullif(current_setting('app.user_id', true), '')::bigint;
$$ LANGUAGE sql STABLE;
