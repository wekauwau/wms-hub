-- atlas:import ../ledger.sql
-- atlas:import ../../public/types/enum_location_type.sql
-- atlas:import ../../public/tables/locations.sql

-- NOTE: helper of validate_stock_movement(). Not for direct use (EXECUTE revoked, see db/grants.sql).
-- Returns the location's type/warehouse and whether it is EFFECTIVELY active
-- (itself + all ancestors). It takes FOR SHARE locks on those rows, so a concurrent
-- deactivation (UPDATE) waits for in-flight movements, while movements never block each other.
CREATE OR REPLACE FUNCTION ledger.lock_and_check_location(
  p_location_id bigint,
  OUT o_type location_type,
  OUT o_warehouse_id bigint,
  OUT o_effective_active boolean
) AS $$
DECLARE
  v_path ltree;
  r record;
BEGIN
  SELECT path, type, warehouse_id INTO v_path, o_type, o_warehouse_id
  FROM public.locations WHERE id = p_location_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'location % not found', p_location_id USING ERRCODE = 'foreign_key_violation';
  END IF;

  o_effective_active := true;
  FOR r IN
    SELECT is_active FROM public.locations WHERE path @> v_path ORDER BY id FOR SHARE
  LOOP
    IF NOT r.is_active THEN
      o_effective_active := false;
    END IF;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp;
