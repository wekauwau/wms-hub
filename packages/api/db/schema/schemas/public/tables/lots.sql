-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import items.sql
-- atlas:import ../types/enum_item_tracking.sql

CREATE TABLE lots (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  item_id bigint NOT NULL,
  -- NOTE: constant, only here so the composite FK below can enforce `items.tracking = 'lot'`
  item_tracking item_tracking NOT NULL GENERATED ALWAYS AS ('lot') STORED,
  lot_no text NOT NULL,
  manufactured_on date,
  expires_on date,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT fk_lots_item FOREIGN KEY (item_id, item_tracking) REFERENCES items (id, tracking),
  CONSTRAINT ux_lots_item_lot_no UNIQUE (item_id, lot_no),
  -- NOTE: target of composite FKs (movements, serials, reservations): "this lot belongs to this item"
  CONSTRAINT ux_lots_id_item UNIQUE (id, item_id),
  CONSTRAINT ck_lot_no_length CHECK (length(lot_no) <= 50),
  CONSTRAINT ck_dates_order CHECK (
    manufactured_on IS NULL OR expires_on IS NULL OR expires_on >= manufactured_on
  )
);

CREATE TRIGGER trg_lots_updated_at
BEFORE UPDATE ON lots
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
