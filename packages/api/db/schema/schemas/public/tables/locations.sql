-- atlas:import ../public.sql
-- atlas:import ../extensions.sql
-- atlas:import ../functions/propagate_location_path.sql
-- atlas:import ../functions/set_location_path.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../types/enum_location_type.sql
-- atlas:import ../types/enum_location_purpose.sql
-- atlas:import uoms.sql

CREATE TABLE locations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  warehouse_id bigint NOT NULL REFERENCES locations, -- self for `type` = 'warehouse'. Derived
  code text NOT NULL,
  name text NOT NULL,
  type location_type NOT NULL, -- immutable
  purpose location_purpose, -- zones only, bins etc. inherit it (see v_locations_effective)
  path ltree NOT NULL, -- derived from `parent_id` + `code`
  parent_id bigint REFERENCES locations,
  address text, -- NULL unless `type` = 'warehouse'
  description text, -- NULL unless `type` = 'warehouse'
  capacity decimal(12, 4),
  uom_id bigint REFERENCES uoms ON DELETE RESTRICT, -- capacity unit
  is_active boolean NOT NULL DEFAULT TRUE, -- temporary, maintenance, etc. Effective state: v_locations_effective
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_locations_path UNIQUE (path),
  CONSTRAINT ck_code_format CHECK (code ~ '^[A-Z0-9_]+$' AND length(code) <= 50),
  CONSTRAINT ck_name_length CHECK (length(name) <= 100),
  CONSTRAINT ck_address_length CHECK (length(address) <= 255),
  CONSTRAINT ck_root_is_warehouse CHECK ((type = 'warehouse') = (parent_id IS NULL)),
  CONSTRAINT ck_purpose_zone_only CHECK ((type = 'zone') = (purpose IS NOT NULL)),
  CONSTRAINT ck_warehouse_only_fields CHECK (
    type = 'warehouse' OR (address IS NULL AND description IS NULL)
  ),
  CONSTRAINT ck_capacity_with_uom CHECK ((capacity IS NULL) = (uom_id IS NULL)),
  CONSTRAINT ck_capacity_positive CHECK (capacity IS NULL OR capacity > 0)
);

-- NOTE: self FKs (parent_id, warehouse_id) stay NO ACTION on purpose:
-- `DELETE FROM locations WHERE path <@ 'KRW'` removes a whole subtree in one statement,
-- ON DELETE RESTRICT would be checked per row and break it

-- NOTE: for warehouse location tree
CREATE INDEX ix_locations_warehouse ON locations (warehouse_id);

CREATE INDEX ix_locations_parent ON locations (parent_id);

CREATE INDEX ix_locations_uom ON locations (uom_id) WHERE uom_id IS NOT NULL;

CREATE INDEX ix_locations_path ON locations USING gist (path);

CREATE TRIGGER trg_locations_set_path
BEFORE INSERT OR UPDATE OF parent_id, code, type ON locations
FOR EACH ROW
EXECUTE FUNCTION set_location_path();

-- NOTE: NOT `UPDATE OF path`: `path` is changed by the BEFORE trigger above, and a column-specific
-- trigger only looks at the columns in the UPDATE's own SET list (BEFORE trigger changes don't count),
-- so it would never fire. pg_trigger_depth() = 0: the subtree rows updated by the function
-- must not re-fire it
CREATE TRIGGER trg_locations_propagate_path
AFTER UPDATE ON locations
FOR EACH ROW
WHEN (old.path IS DISTINCT FROM new.path AND pg_trigger_depth() = 0)
EXECUTE FUNCTION propagate_location_path();

CREATE TRIGGER trg_locations_updated_at
BEFORE UPDATE ON locations
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();

-- NOTE: code/path overlapping:
-- - `code` = source of truth, `path` = derived. Edit `code`, then `path` got derived via `set_location_path()` and `propagate_location_path()`
-- - `UNIQUE (path)` is what enforces "code unique among siblings" (path is deterministic from parent + code),
--   and gives a btree for `path = $1` lookups (barcode scan) and ORDER BY path

CREATE TRIGGER trg_locations_sync_root_warehouse
AFTER INSERT ON locations
FOR EACH ROW
WHEN (NEW.parent_id IS NULL AND pg_trigger_depth() = 0)
EXECUTE FUNCTION sync_root_warehouse_id();
