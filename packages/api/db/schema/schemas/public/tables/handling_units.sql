-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../functions/check_is_warehouse.sql
-- atlas:import ../types/enum_handling_unit_type.sql
-- atlas:import ../types/enum_handling_unit_status.sql
-- atlas:import locations.sql

-- NOTE: pallets/racks (flat, no nesting in v1). Contents are NOT stored here:
-- they are the stock_balances rows with this handling_unit_id.
-- `location_id` is a cache written by the ledger trigger only (NULL = empty or outside)
CREATE TABLE handling_units (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  warehouse_id bigint NOT NULL REFERENCES locations ON DELETE RESTRICT,
  code text NOT NULL UNIQUE, -- printed on the label (e.g. SSCC), keep it immutable
  type handling_unit_type NOT NULL,
  status handling_unit_status NOT NULL DEFAULT 'active',
  location_id bigint REFERENCES locations ON DELETE RESTRICT, -- derived
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_code_format CHECK (code ~ '^[A-Z0-9_-]+$' AND length(code) <= 50)
);

CREATE INDEX ix_handling_units_warehouse ON handling_units (warehouse_id);

CREATE INDEX ix_handling_units_location ON handling_units (location_id) WHERE location_id IS NOT NULL;

CREATE TRIGGER trg_handling_units_check_warehouse
BEFORE INSERT OR UPDATE OF warehouse_id ON handling_units
FOR EACH ROW
EXECUTE FUNCTION check_is_warehouse('warehouse_id');

CREATE TRIGGER trg_handling_units_updated_at
BEFORE UPDATE ON handling_units
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
