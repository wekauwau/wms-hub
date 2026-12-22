-- atlas:import ../ledger.sql
-- atlas:import ../seq_move_group.sql
-- atlas:import ../types/enum_movement_type.sql
-- atlas:import ../types/enum_movement_reason.sql
-- atlas:import ../functions/validate_stock_movement.sql
-- atlas:import ../functions/apply_stock_movement.sql
-- atlas:import ../functions/check_handling_unit_single_location.sql
-- atlas:import ../../public/functions/forbid_modification.sql
-- atlas:import ../../public/tables/users.sql
-- atlas:import ../../public/tables/items.sql
-- atlas:import ../../public/tables/lots.sql
-- atlas:import ../../public/tables/item_serials.sql
-- atlas:import ../../public/tables/locations.sql
-- atlas:import ../../public/tables/handling_units.sql
-- atlas:import ../../public/tables/receipt_lines.sql
-- atlas:import ../../public/tables/shipment_lines.sql

-- NOTE: APPEND-ONLY fact table, the source of truth for stock.
-- - wms_app: INSERT + SELECT only. Corrections are `reversal` rows, never UPDATE/DELETE
-- - qty is in the item's base UoM, always > 0, direction comes from from/to
-- - NULL from = stock enters from outside, NULL to = stock leaves
-- - no public_id: movements are listed by item/location/document, not addressed one by one
-- - every FK is RESTRICT: a location/item/document that has history can only be deactivated/cancelled
-- - `id` order is insertion order, NOT commit order: don't tail the ledger with `id > last_seen`
CREATE TABLE ledger.stock_movements (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  item_id bigint NOT NULL REFERENCES public.items ON DELETE RESTRICT,
  lot_id bigint,
  serial_id bigint,
  from_location_id bigint REFERENCES public.locations ON DELETE RESTRICT,
  to_location_id bigint REFERENCES public.locations ON DELETE RESTRICT,
  from_handling_unit_id bigint REFERENCES public.handling_units ON DELETE RESTRICT,
  to_handling_unit_id bigint REFERENCES public.handling_units ON DELETE RESTRICT,
  qty decimal(18, 4) NOT NULL,
  movement_type ledger.movement_type NOT NULL,
  reason_code ledger.movement_reason,
  receipt_line_id bigint REFERENCES public.receipt_lines ON DELETE RESTRICT,
  shipment_line_id bigint REFERENCES public.shipment_lines ON DELETE RESTRICT,
  -- NOTE: rows of one physical action (e.g. a pallet move = one row per item/lot on it)
  -- share a group id. Default = every row is its own group
  move_group_id bigint NOT NULL DEFAULT nextval('ledger.seq_move_group'),
  -- NOTE: client generated (scanner/app, uuidv7). A retry after a timeout must not post twice
  idempotency_key uuid,
  reversal_of_id bigint REFERENCES ledger.stock_movements ON DELETE RESTRICT,
  actor_id bigint NOT NULL REFERENCES public.users ON DELETE RESTRICT, -- default: SET LOCAL app.user_id
  occurred_at timestamptz NOT NULL DEFAULT now(), -- business time
  created_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT fk_stock_movements_lot FOREIGN KEY (lot_id, item_id) REFERENCES public.lots (id, item_id),
  CONSTRAINT fk_stock_movements_serial FOREIGN KEY (serial_id, item_id) REFERENCES public.item_serials (id, item_id),
  CONSTRAINT ck_qty_positive CHECK (qty > 0),
  CONSTRAINT ck_serial_qty CHECK (serial_id IS NULL OR qty = 1),
  CONSTRAINT ck_direction CHECK (
    CASE movement_type
      WHEN 'receive' THEN from_location_id IS NULL AND to_location_id IS NOT NULL
      WHEN 'adjust_in' THEN from_location_id IS NULL AND to_location_id IS NOT NULL
      WHEN 'ship' THEN from_location_id IS NOT NULL AND to_location_id IS NULL
      WHEN 'adjust_out' THEN from_location_id IS NOT NULL AND to_location_id IS NULL
      WHEN 'scrap' THEN from_location_id IS NOT NULL AND to_location_id IS NULL
      WHEN 'return_to_supplier' THEN from_location_id IS NOT NULL AND to_location_id IS NULL
      WHEN 'reversal' THEN from_location_id IS NOT NULL OR to_location_id IS NOT NULL
      ELSE from_location_id IS NOT NULL AND to_location_id IS NOT NULL -- putaway, transfer, pick
    END
  ),
  CONSTRAINT ck_handling_unit_needs_location CHECK (
    (from_handling_unit_id IS NULL OR from_location_id IS NOT NULL)
    AND (to_handling_unit_id IS NULL OR to_location_id IS NOT NULL)
  ),
  -- NOTE: pack/unpack at the same location is fine, a move that changes nothing is not
  CONSTRAINT ck_not_a_noop CHECK (
    from_location_id IS DISTINCT FROM to_location_id
    OR from_handling_unit_id IS DISTINCT FROM to_handling_unit_id
  ),
  CONSTRAINT ck_single_document_ref CHECK (num_nonnulls(receipt_line_id, shipment_line_id) <= 1),
  CONSTRAINT ck_reversal CHECK ((movement_type = 'reversal') = (reversal_of_id IS NOT NULL))
);

-- NOTE: a movement can be reversed once
CREATE UNIQUE INDEX ux_stock_movements_reversal_of ON ledger.stock_movements (reversal_of_id)
WHERE reversal_of_id IS NOT NULL;

CREATE UNIQUE INDEX ux_stock_movements_idempotency_key ON ledger.stock_movements (idempotency_key)
WHERE idempotency_key IS NOT NULL;

CREATE INDEX ix_stock_movements_item ON ledger.stock_movements (item_id, id DESC);

CREATE INDEX ix_stock_movements_from_location ON ledger.stock_movements (from_location_id)
WHERE from_location_id IS NOT NULL;

CREATE INDEX ix_stock_movements_to_location ON ledger.stock_movements (to_location_id)
WHERE to_location_id IS NOT NULL;

CREATE INDEX ix_stock_movements_lot ON ledger.stock_movements (lot_id) WHERE lot_id IS NOT NULL;

CREATE INDEX ix_stock_movements_serial ON ledger.stock_movements (serial_id) WHERE serial_id IS NOT NULL;

CREATE INDEX ix_stock_movements_from_handling_unit ON ledger.stock_movements (from_handling_unit_id)
WHERE from_handling_unit_id IS NOT NULL;

CREATE INDEX ix_stock_movements_to_handling_unit ON ledger.stock_movements (to_handling_unit_id)
WHERE to_handling_unit_id IS NOT NULL;

CREATE INDEX ix_stock_movements_receipt_line ON ledger.stock_movements (receipt_line_id)
WHERE receipt_line_id IS NOT NULL;

CREATE INDEX ix_stock_movements_shipment_line ON ledger.stock_movements (shipment_line_id)
WHERE shipment_line_id IS NOT NULL;

CREATE INDEX ix_stock_movements_move_group ON ledger.stock_movements (move_group_id);

CREATE INDEX ix_stock_movements_actor ON ledger.stock_movements (actor_id);

-- NOTE: time range scans over an append-only table
CREATE INDEX ix_stock_movements_occurred_at ON ledger.stock_movements USING brin (occurred_at);

CREATE TRIGGER trg_stock_movements_validate
BEFORE INSERT ON ledger.stock_movements
FOR EACH ROW
EXECUTE FUNCTION ledger.validate_stock_movement();

CREATE TRIGGER trg_stock_movements_apply
AFTER INSERT ON ledger.stock_movements
FOR EACH ROW
EXECUTE FUNCTION ledger.apply_stock_movement();

CREATE CONSTRAINT TRIGGER trg_stock_movements_handling_unit_single_location
AFTER INSERT ON ledger.stock_movements
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION ledger.check_handling_unit_single_location();

CREATE TRIGGER trg_stock_movements_append_only
BEFORE UPDATE OR DELETE ON ledger.stock_movements
FOR EACH ROW
EXECUTE FUNCTION public.forbid_modification();

CREATE TRIGGER trg_stock_movements_no_truncate
BEFORE TRUNCATE ON ledger.stock_movements
FOR EACH STATEMENT
EXECUTE FUNCTION public.forbid_modification();
