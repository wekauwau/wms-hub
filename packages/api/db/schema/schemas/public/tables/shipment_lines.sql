-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import shipments.sql
-- atlas:import shipment_containers.sql
-- atlas:import items.sql

-- NOTE: no public_id: addressed through the parent (shipments.public_id + line_no)
CREATE TABLE shipment_lines (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  shipment_id bigint NOT NULL REFERENCES shipments ON DELETE CASCADE,
  line_no smallint NOT NULL,
  item_id bigint NOT NULL REFERENCES items ON DELETE RESTRICT,
  qty decimal(18, 4) NOT NULL, -- ordered, base UoM
  picked_qty decimal(18, 4) NOT NULL DEFAULT 0, -- derived: ledger trigger
  shipped_qty decimal(18, 4) NOT NULL DEFAULT 0, -- derived: ledger trigger
  container_id bigint,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_shipment_lines_line_no UNIQUE (shipment_id, line_no),
  -- NOTE: the container must belong to the same shipment
  CONSTRAINT fk_shipment_lines_container FOREIGN KEY (container_id, shipment_id)
  REFERENCES shipment_containers (id, shipment_id),
  CONSTRAINT ck_qty_positive CHECK (qty > 0),
  CONSTRAINT ck_picked_qty CHECK (picked_qty >= 0 AND picked_qty <= qty),
  CONSTRAINT ck_shipped_qty CHECK (shipped_qty >= 0 AND shipped_qty <= picked_qty),
  -- NOTE: target of the composite FK from stock_reservations: "this line is for this item"
  CONSTRAINT ux_shipment_lines_id_item UNIQUE (id, item_id)
);

CREATE INDEX ix_shipment_lines_item ON shipment_lines (item_id);

CREATE INDEX ix_shipment_lines_container ON shipment_lines (container_id) WHERE container_id IS NOT NULL;

CREATE TRIGGER trg_shipment_lines_updated_at
BEFORE UPDATE ON shipment_lines
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
