-- atlas:import ../public.sql
-- atlas:import ../extensions.sql
-- atlas:import ../types/enum_location_type.sql

-- NOTE: derives `path` and `warehouse_id` from `code` + `parent_id`, and guards the hierarchy:
-- - code format (checked here too, because BEFORE triggers run before CHECK constraints
--   and text2ltree() would otherwise fail with an opaque error)
-- - a child's type must sort after its parent's type (enum order), so cycles are impossible
-- - only zones can sit directly under a warehouse (so every aisle/shelf/bin has a zone ancestor)
-- - type is immutable
CREATE OR REPLACE FUNCTION set_location_path()
RETURNS trigger AS $$
DECLARE
  parent_path ltree;
  parent_warehouse_id bigint;
  parent_type location_type;
BEGIN
  IF NEW.code !~ '^[A-Z0-9_]+$' THEN
    RAISE EXCEPTION 'location code % must match [A-Z0-9_]+', NEW.code
      USING ERRCODE = 'check_violation', CONSTRAINT = 'ck_code_format';
  END IF;

  IF TG_OP = 'UPDATE' AND NEW.type IS DISTINCT FROM OLD.type THEN
    RAISE EXCEPTION 'location type is immutable (location %)', OLD.id
      USING ERRCODE = 'integrity_constraint_violation';
  END IF;

  IF NEW.parent_id IS NULL THEN
    -- root/warehouse-level location: path is just its own code,
    -- and it is its own warehouse
    NEW.path := text2ltree(NEW.code);
    NEW.warehouse_id := NEW.id;
  ELSE
    -- FOR SHARE: a concurrent rename/move of the parent waits for this
    -- transaction (and the other way around), so a child never gets a stale path
    SELECT path, warehouse_id, type
    INTO parent_path, parent_warehouse_id, parent_type
    FROM locations
    WHERE id = NEW.parent_id
    FOR SHARE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Parent location % not found', NEW.parent_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    IF NEW.type <= parent_type THEN
      RAISE EXCEPTION 'a % cannot be placed under a %', NEW.type, parent_type
        USING ERRCODE = 'check_violation', CONSTRAINT = 'ck_location_hierarchy';
    END IF;

    IF parent_type = 'warehouse' AND NEW.type <> 'zone' THEN
      RAISE EXCEPTION 'only zones can be placed directly under a warehouse (got %)', NEW.type
        USING ERRCODE = 'check_violation', CONSTRAINT = 'ck_location_hierarchy';
    END IF;

    NEW.path := parent_path || text2ltree(NEW.code);
    NEW.warehouse_id := parent_warehouse_id;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
