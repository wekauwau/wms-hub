-- atlas:import ../public.sql
-- atlas:import ../tables/locations.sql

-- NOTE: FK can't enforce "must be `type = warehouse`" and CHECK can't query another table.
-- Reusable trigger function: pass the column name as the trigger argument, e.g.
--   EXECUTE FUNCTION check_is_warehouse('warehouse_id')
CREATE OR REPLACE FUNCTION check_is_warehouse()
RETURNS trigger AS $$
DECLARE
  v_col text := TG_ARGV[0];
  v_id bigint := (to_jsonb(NEW) ->> TG_ARGV[0])::bigint;
BEGIN
  -- NOTE: NULL: nothing to check (e.g. user_roles global grant)
  IF v_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM locations WHERE id = v_id AND type = 'warehouse'
  ) THEN
    RAISE EXCEPTION '%.% = % is not a warehouse', TG_TABLE_NAME, v_col, v_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
