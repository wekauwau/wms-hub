-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../functions/check_item_uom_dimension.sql
-- atlas:import items.sql
-- atlas:import uoms.sql

-- NOTE: 1 `uom_id` = `factor` base units of the item. e.g. box of 12 pcs: factor = 12
CREATE TABLE item_uoms (
  item_id bigint NOT NULL REFERENCES items ON DELETE CASCADE,
  uom_id bigint NOT NULL REFERENCES uoms ON DELETE RESTRICT,
  factor decimal(18, 6) NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  PRIMARY KEY (item_id, uom_id),
  CONSTRAINT ck_factor_positive CHECK (factor > 0)
);

CREATE INDEX ix_item_uoms_uom ON item_uoms (uom_id);

CREATE TRIGGER trg_item_uoms_check_dimension
BEFORE INSERT OR UPDATE OF item_id, uom_id ON item_uoms
FOR EACH ROW
EXECUTE FUNCTION check_item_uom_dimension();

CREATE TRIGGER trg_item_uoms_updated_at
BEFORE UPDATE ON item_uoms
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
