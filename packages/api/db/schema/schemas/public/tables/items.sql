-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../functions/forbid_item_semantics_change.sql
-- atlas:import ../types/enum_item_tracking.sql
-- atlas:import uoms.sql

-- NOTE: every quantity in the system (documents, ledger, balances) is in the item's base UoM.
-- `item_uoms` is only used to convert user input/display.
CREATE TABLE items (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  sku text NOT NULL UNIQUE,
  name text NOT NULL,
  description text,
  base_uom_id bigint NOT NULL REFERENCES uoms ON DELETE RESTRICT,
  tracking item_tracking NOT NULL DEFAULT 'none',
  weight_kg decimal(12, 4),
  length_mm decimal(12, 2),
  width_mm decimal(12, 2),
  height_mm decimal(12, 2),
  is_active boolean NOT NULL DEFAULT TRUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  -- NOTE: target of the composite FKs from lots/item_serials (a lot can only belong to a lot-tracked item)
  CONSTRAINT ux_items_id_tracking UNIQUE (id, tracking),
  CONSTRAINT ck_sku_format CHECK (sku ~ '^[A-Z0-9][A-Z0-9._/-]*$' AND length(sku) <= 50),
  CONSTRAINT ck_name_length CHECK (length(name) <= 255),
  CONSTRAINT ck_dimensions_positive CHECK (
    coalesce(weight_kg, 1) > 0 AND coalesce(length_mm, 1) > 0
    AND coalesce(width_mm, 1) > 0 AND coalesce(height_mm, 1) > 0
  )
);

CREATE INDEX ix_items_base_uom ON items (base_uom_id);

CREATE TRIGGER trg_items_forbid_semantics_change
BEFORE UPDATE OF tracking, base_uom_id ON items
FOR EACH ROW
EXECUTE FUNCTION forbid_item_semantics_change();

CREATE TRIGGER trg_items_updated_at
BEFORE UPDATE ON items
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
