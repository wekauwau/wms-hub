-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../types/enum_reservation_status.sql
-- atlas:import shipment_lines.sql
-- atlas:import lots.sql
-- atlas:import item_serials.sql

-- NOTE: soft (warehouse-level) reservation: "N of item X are promised to this shipment line".
-- No location here, the pick movement decides where it comes from.
-- Warehouse = shipments.warehouse_id (not duplicated). Create via reserve_stock(): it takes a lock and
-- checks availability, a plain INSERT does neither.
-- Consumed (`fulfilled_qty`) by `pick` movements, see ledger.apply_stock_movement().
-- Serial-tracked items reserve the specific unit (`serial_id`).
CREATE TABLE stock_reservations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  shipment_line_id bigint NOT NULL,
  item_id bigint NOT NULL,
  lot_id bigint, -- NULL = any lot
  serial_id bigint,
  qty decimal(18, 4) NOT NULL,
  fulfilled_qty decimal(18, 4) NOT NULL DEFAULT 0,
  status reservation_status NOT NULL DEFAULT 'active',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  -- NOTE: the reservation's item must be the line's item
  CONSTRAINT fk_stock_reservations_line FOREIGN KEY (shipment_line_id, item_id)
  REFERENCES shipment_lines (id, item_id) ON DELETE CASCADE,
  CONSTRAINT fk_stock_reservations_lot FOREIGN KEY (lot_id, item_id) REFERENCES lots (id, item_id),
  CONSTRAINT fk_stock_reservations_serial FOREIGN KEY (serial_id, item_id) REFERENCES item_serials (id, item_id),
  CONSTRAINT ck_qty_positive CHECK (qty > 0),
  CONSTRAINT ck_fulfilled_qty CHECK (fulfilled_qty >= 0 AND fulfilled_qty <= qty),
  CONSTRAINT ck_serial_qty CHECK (serial_id IS NULL OR qty = 1)
);

-- NOTE: a serial can only be promised once
CREATE UNIQUE INDEX ux_stock_reservations_serial_open
ON stock_reservations (serial_id)
WHERE serial_id IS NOT NULL AND status IN ('active', 'short');

CREATE INDEX ix_stock_reservations_line ON stock_reservations (shipment_line_id);

CREATE INDEX ix_stock_reservations_item ON stock_reservations (item_id) WHERE status IN ('active', 'short');

-- NOTE: FK check (the unique index above is partial on status)
CREATE INDEX ix_stock_reservations_serial ON stock_reservations (serial_id) WHERE serial_id IS NOT NULL;

CREATE INDEX ix_stock_reservations_lot ON stock_reservations (lot_id) WHERE lot_id IS NOT NULL;

CREATE TRIGGER trg_stock_reservations_updated_at
BEFORE UPDATE ON stock_reservations
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
