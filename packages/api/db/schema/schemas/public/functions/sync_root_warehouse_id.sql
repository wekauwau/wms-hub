-- packages/api/db/schema/schemas/public/functions/sync_root_warehouse_id.sql
-- atlas:import ../public.sql
-- atlas:import ../tables/locations.sql

CREATE OR REPLACE FUNCTION sync_root_warehouse_id()
RETURNS trigger AS $$
BEGIN
  IF NEW.parent_id IS NULL AND NEW.warehouse_id IS DISTINCT FROM NEW.id THEN
    UPDATE locations
    SET warehouse_id = NEW.id
    WHERE id = NEW.id;
  END IF;
  RETURN NULL;
END;
$$ LANGUAGE plpgsql;
