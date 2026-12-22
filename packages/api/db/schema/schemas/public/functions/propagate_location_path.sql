-- atlas:import ../public.sql
-- atlas:import ../extensions.sql

-- NOTE: propagate a path change to the whole subtree in ONE statement.
-- The trigger is created with WHEN (pg_trigger_depth() = 0) so the rows updated
-- here do not re-fire it (otherwise every descendant would scan its own subtree again)
CREATE OR REPLACE FUNCTION propagate_location_path()
RETURNS trigger AS $$
BEGIN
  UPDATE locations
  SET path = NEW.path || subpath(path, nlevel(OLD.path)),
      warehouse_id = NEW.warehouse_id
  WHERE path <@ OLD.path AND id <> NEW.id;

  RETURN NULL;
END;
$$ LANGUAGE plpgsql;
