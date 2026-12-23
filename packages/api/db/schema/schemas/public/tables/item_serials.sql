-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../types/enum_item_tracking.sql
-- atlas:import ../types/enum_serial_status.sql
-- atlas:import items.sql
-- atlas:import lots.sql
-- atlas:import locations.sql
-- atlas:import handling_units.sql

-- NOTE: one row per physical unit (car body, engine, ...) of a serial-tracked item.
-- `status`, `location_id`, `handling_unit_id` are caches written by the ledger trigger only,
-- the ledger validates every movement against them ("is unit X really in bin Y?")
CREATE TABLE item_serials (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  item_id bigint NOT NULL,
  -- NOTE: constant, only here so the composite FK below can enforce `items.tracking = 'serial'`
  item_tracking item_tracking NOT NULL GENERATED ALWAYS AS ('serial') STORED,
  serial_no text NOT NULL,
  lot_id bigint,
  status serial_status NOT NULL DEFAULT 'registered',
  location_id bigint REFERENCES locations ON DELETE RESTRICT,
  handling_unit_id bigint REFERENCES handling_units ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT fk_item_serials_item FOREIGN KEY (item_id, item_tracking) REFERENCES items (id, tracking),
  CONSTRAINT fk_item_serials_lot FOREIGN KEY (lot_id, item_id) REFERENCES lots (id, item_id),
  CONSTRAINT ux_item_serials_item_serial_no UNIQUE (item_id, serial_no),
  -- NOTE: target of composite FKs (movements, reservations): "this serial belongs to this item"
  CONSTRAINT ux_item_serials_id_item UNIQUE (id, item_id),
  CONSTRAINT ck_serial_no_length CHECK (length(serial_no) <= 100),
  CONSTRAINT ck_in_stock_has_location CHECK ((status = 'in_stock') = (location_id IS NOT NULL)),
  CONSTRAINT ck_handling_unit_needs_location CHECK (handling_unit_id IS NULL OR location_id IS NOT NULL)
);

CREATE INDEX ix_item_serials_lot ON item_serials (lot_id) WHERE lot_id IS NOT NULL;

CREATE INDEX ix_item_serials_location ON item_serials (location_id) WHERE location_id IS NOT NULL;

CREATE INDEX ix_item_serials_handling_unit ON item_serials (handling_unit_id) WHERE handling_unit_id IS NOT NULL;

CREATE TRIGGER trg_item_serials_updated_at
BEFORE UPDATE ON item_serials
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
