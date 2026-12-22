-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../types/enum_uom_dimension.sql

-- NOTE: one table for item quantities AND location capacity units (pallet positions, kg, m3, ...).
-- Lookup table: no public_id, the API addresses it by `code`
CREATE TABLE uoms (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code text NOT NULL UNIQUE,
  name text NOT NULL,
  dimension uom_dimension NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_code_format CHECK (code ~ '^[A-Z0-9_]+$' AND length(code) <= 20),
  CONSTRAINT ck_name_length CHECK (length(name) <= 100)
);

CREATE TRIGGER trg_uoms_updated_at
BEFORE UPDATE ON uoms
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
