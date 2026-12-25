-- squawk-ignore-file prefer-robust-stmts,require-concurrent-index-creation,ban-drop-table,ban-drop-function,ban-drop-trigger,ban-drop-view,prefer-bigint-over-int

-- migrate:up
SET lock_timeout = '1s';
SET statement_timeout = '5s';

-- ============================================================================
-- 1. Stock Balances
-- ============================================================================

CREATE TABLE public.stock_balances (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  warehouse_id bigint NOT NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  location_id bigint NOT NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  item_id bigint NOT NULL REFERENCES public.items (id) ON DELETE RESTRICT,
  lot_id bigint NULL,
  handling_unit_id bigint NULL,
  on_hand_qty numeric(18, 4) NOT NULL DEFAULT 0,
  reserved_qty numeric(18, 4) NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_stock_balances_on_hand_non_negative CHECK (on_hand_qty >= 0),
  CONSTRAINT ck_stock_balances_reserved_non_negative CHECK (reserved_qty >= 0),
  CONSTRAINT ck_stock_balances_reserved_lte_on_hand CHECK (reserved_qty <= on_hand_qty),
  CONSTRAINT fk_stock_balances_lot_item FOREIGN KEY (lot_id, item_id)
  REFERENCES public.lots (id, item_id) ON DELETE RESTRICT,
  CONSTRAINT fk_stock_balances_hu_warehouse FOREIGN KEY (handling_unit_id, warehouse_id)
  REFERENCES public.handling_units (id, warehouse_id) ON DELETE RESTRICT
);

CREATE UNIQUE INDEX ux_stock_balances_bucket
ON public.stock_balances (
  warehouse_id,
  location_id,
  item_id,
  coalesce(lot_id, 0),
  coalesce(handling_unit_id, 0)
);

CREATE INDEX ix_stock_balances_item_warehouse
ON public.stock_balances (item_id, warehouse_id);

CREATE INDEX ix_stock_balances_location_id
ON public.stock_balances (location_id);

CREATE TRIGGER trg_stock_balances_set_updated_at
BEFORE UPDATE ON public.stock_balances
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.check_stock_balance_location()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_wh_id bigint;
BEGIN
  SELECT warehouse_id INTO v_wh_id
    FROM public.locations
   WHERE id = NEW.location_id;

  IF v_wh_id IS DISTINCT FROM NEW.warehouse_id THEN
    RAISE EXCEPTION 'stock_balances.location_id % does not belong to warehouse %', NEW.location_id, NEW.warehouse_id
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_stock_balances_check_location
BEFORE INSERT OR UPDATE OF warehouse_id, location_id ON public.stock_balances
FOR EACH ROW
EXECUTE FUNCTION public.check_stock_balance_location();

-- ============================================================================
-- 2. Stock Reservations & reserve_stock()
-- ============================================================================

CREATE TABLE public.stock_reservations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  stock_balance_id bigint NOT NULL REFERENCES public.stock_balances (id) ON DELETE RESTRICT,
  shipment_line_id bigint NOT NULL REFERENCES public.shipment_lines (id) ON DELETE CASCADE,
  reserved_qty numeric(18, 4) NOT NULL,
  status text NOT NULL DEFAULT 'active',
  created_by bigint NULL REFERENCES public.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_stock_reservations_qty_positive CHECK (reserved_qty > 0),
  CONSTRAINT ck_stock_reservations_status CHECK (
    status IN ('active', 'released', 'consumed', 'cancelled')
  )
);

CREATE INDEX ix_stock_reservations_balance_active
ON public.stock_reservations (stock_balance_id)
WHERE status = 'active';

CREATE INDEX ix_stock_reservations_shipment_line
ON public.stock_reservations (shipment_line_id);

CREATE TRIGGER trg_stock_reservations_set_updated_at
BEFORE UPDATE ON public.stock_reservations
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.reserve_stock(
  p_stock_balance_id bigint,
  p_shipment_line_id bigint,
  p_qty numeric(18, 4),
  p_actor_id bigint DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
  v_balance        public.stock_balances%ROWTYPE;
  v_reservation_id bigint;
BEGIN
  IF p_qty IS NULL OR p_qty <= 0 THEN
    RAISE EXCEPTION 'reservation qty must be positive'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT *
    INTO v_balance
    FROM public.stock_balances
   WHERE id = p_stock_balance_id
     FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'stock_balance % does not exist', p_stock_balance_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.shipment_lines WHERE id = p_shipment_line_id) THEN
    RAISE EXCEPTION 'shipment_line % does not exist', p_shipment_line_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  -- Tightened availability check: cannot reserve more than unreserved on-hand stock
  IF (v_balance.on_hand_qty - v_balance.reserved_qty) < p_qty THEN
    RAISE EXCEPTION 'insufficient available stock on balance %: available %, requested %',
      p_stock_balance_id,
      (v_balance.on_hand_qty - v_balance.reserved_qty),
      p_qty
      USING ERRCODE = 'check_violation';
  END IF;

  UPDATE public.stock_balances
     SET reserved_qty = reserved_qty + p_qty
   WHERE id = p_stock_balance_id;

  INSERT INTO public.stock_reservations (
    stock_balance_id,
    shipment_line_id,
    reserved_qty,
    status,
    created_by
  )
  VALUES (
    p_stock_balance_id,
    p_shipment_line_id,
    p_qty,
    'active',
    p_actor_id
  )
  RETURNING id INTO v_reservation_id;

  RETURN v_reservation_id;
END;
$$;

-- ============================================================================
-- 3. Ledger: Stock Movements & Document Status Events
-- ============================================================================

CREATE TABLE ledger.stock_movements (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  warehouse_id bigint NOT NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  item_id bigint NOT NULL REFERENCES public.items (id) ON DELETE RESTRICT,
  lot_id bigint NULL,
  serial_id bigint NULL,
  handling_unit_id bigint NULL,
  from_location_id bigint NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  to_location_id bigint NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  qty numeric(18, 4) NOT NULL,
  movement_type text NOT NULL,
  ref_doc_type text NULL,
  ref_doc_id bigint NULL,
  actor_id bigint NULL REFERENCES public.users (id) ON DELETE SET NULL,
  occurred_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_stock_movements_qty_positive CHECK (qty > 0),
  CONSTRAINT ck_stock_movements_type CHECK (
    movement_type IN ('receive', 'putaway', 'transfer', 'pick', 'ship', 'adjust', 'return')
  ),
  CONSTRAINT ck_stock_movements_locations CHECK (
    (movement_type = 'receive' AND from_location_id IS NULL AND to_location_id IS NOT NULL)
    OR (movement_type = 'ship' AND from_location_id IS NOT NULL AND to_location_id IS NULL)
    OR (
      movement_type IN ('putaway', 'transfer', 'pick', 'return')
      AND from_location_id IS NOT NULL AND to_location_id IS NOT NULL
      AND from_location_id <> to_location_id
    )
    OR (movement_type = 'adjust' AND (from_location_id IS NOT NULL OR to_location_id IS NOT NULL))
  ),
  CONSTRAINT fk_stock_movements_lot_item FOREIGN KEY (lot_id, item_id)
  REFERENCES public.lots (id, item_id) ON DELETE RESTRICT,
  CONSTRAINT fk_stock_movements_serial_item FOREIGN KEY (serial_id, item_id)
  REFERENCES public.item_serials (id, item_id) ON DELETE RESTRICT,
  CONSTRAINT fk_stock_movements_hu_warehouse FOREIGN KEY (handling_unit_id, warehouse_id)
  REFERENCES public.handling_units (id, warehouse_id) ON DELETE RESTRICT
);

CREATE INDEX ix_ledger_stock_movements_warehouse_time
ON ledger.stock_movements (warehouse_id, occurred_at DESC);

CREATE INDEX ix_ledger_stock_movements_item_time
ON ledger.stock_movements (item_id, occurred_at DESC);

CREATE INDEX ix_ledger_stock_movements_ref_doc
ON ledger.stock_movements (ref_doc_type, ref_doc_id)
WHERE ref_doc_type IS NOT NULL AND ref_doc_id IS NOT NULL;

CREATE TABLE ledger.document_status_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  doc_type text NOT NULL,
  doc_id bigint NOT NULL,
  from_status text NULL,
  to_status text NOT NULL,
  changed_by bigint NULL REFERENCES public.users (id) ON DELETE SET NULL,
  reason text NULL,
  occurred_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_doc_status_events_doc_type CHECK (doc_type IN ('receipt', 'shipment'))
);

CREATE INDEX ix_ledger_doc_status_events_doc
ON ledger.document_status_events (doc_type, doc_id, occurred_at DESC);

CREATE OR REPLACE FUNCTION ledger.record_receipt_status_event()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO ledger.document_status_events (doc_type, doc_id, from_status, to_status)
    VALUES ('receipt', NEW.id, NULL, NEW.status);
    RETURN NEW;
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    INSERT INTO ledger.document_status_events (doc_type, doc_id, from_status, to_status)
    VALUES ('receipt', NEW.id, OLD.status, NEW.status);
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_receipts_record_status_event
AFTER INSERT OR UPDATE OF status ON public.receipts
FOR EACH ROW
EXECUTE FUNCTION ledger.record_receipt_status_event();

CREATE OR REPLACE FUNCTION ledger.record_shipment_status_event()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO ledger.document_status_events (doc_type, doc_id, from_status, to_status)
    VALUES ('shipment', NEW.id, NULL, NEW.status);
    RETURN NEW;
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    INSERT INTO ledger.document_status_events (doc_type, doc_id, from_status, to_status)
    VALUES ('shipment', NEW.id, OLD.status, NEW.status);
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_shipments_record_status_event
AFTER INSERT OR UPDATE OF status ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION ledger.record_shipment_status_event();

-- ============================================================================
-- 4. Audit: Generic Change Log & Trigger
-- ============================================================================

CREATE TABLE audit.change_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  schema_name text NOT NULL,
  table_name text NOT NULL,
  row_pk text NOT NULL,
  operation text NOT NULL,
  old_data jsonb NULL,
  new_data jsonb NULL,
  actor_id bigint NULL,
  occurred_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_audit_change_log_op CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE'))
);

CREATE INDEX ix_audit_change_log_table_time
ON audit.change_log (schema_name, table_name, occurred_at DESC);

CREATE OR REPLACE FUNCTION audit.log_row_change()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_pk   text;
  v_old  jsonb;
  v_new  jsonb;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_new := to_jsonb(NEW);
    v_pk  := COALESCE(v_new->>'id', '');
    INSERT INTO audit.change_log (schema_name, table_name, row_pk, operation, old_data, new_data)
    VALUES (TG_TABLE_SCHEMA, TG_TABLE_NAME, v_pk, TG_OP, NULL, v_new);
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' THEN
    v_old := to_jsonb(OLD);
    v_new := to_jsonb(NEW);
    v_pk  := COALESCE(v_new->>'id', v_old->>'id', '');
    INSERT INTO audit.change_log (schema_name, table_name, row_pk, operation, old_data, new_data)
    VALUES (TG_TABLE_SCHEMA, TG_TABLE_NAME, v_pk, TG_OP, v_old, v_new);
    RETURN NEW;
  ELSE
    v_old := to_jsonb(OLD);
    v_pk  := COALESCE(v_old->>'id', '');
    INSERT INTO audit.change_log (schema_name, table_name, row_pk, operation, old_data, new_data)
    VALUES (TG_TABLE_SCHEMA, TG_TABLE_NAME, v_pk, TG_OP, v_old, NULL);
    RETURN OLD;
  END IF;
END;
$$;

CREATE TRIGGER trg_audit_receipts
AFTER INSERT OR UPDATE OR DELETE ON public.receipts
FOR EACH ROW
EXECUTE FUNCTION audit.log_row_change();

CREATE TRIGGER trg_audit_shipments
AFTER INSERT OR UPDATE OR DELETE ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION audit.log_row_change();

CREATE TRIGGER trg_audit_stock_reservations
AFTER INSERT OR UPDATE OR DELETE ON public.stock_reservations
FOR EACH ROW
EXECUTE FUNCTION audit.log_row_change();

-- ============================================================================
-- 5. Reporting / Operational Views
-- ============================================================================

CREATE OR REPLACE VIEW public.v_available_stock AS
SELECT
  sb.id,
  sb.public_id,
  sb.warehouse_id,
  wh.code AS warehouse_code,
  sb.location_id,
  loc.code AS location_code,
  loc.path AS location_path,
  sb.item_id,
  it.sku,
  it.name AS item_name,
  it.tracking_mode,
  sb.lot_id,
  l.lot_code,
  l.expires_at,
  sb.handling_unit_id,
  hu.code AS handling_unit_code,
  sb.on_hand_qty,
  sb.reserved_qty,
  sb.updated_at,
  (sb.on_hand_qty - sb.reserved_qty) AS available_qty
FROM public.stock_balances AS sb
INNER JOIN public.locations AS wh
  ON sb.warehouse_id = wh.id
INNER JOIN public.locations AS loc
  ON sb.location_id = loc.id
INNER JOIN public.items AS it
  ON sb.item_id = it.id
LEFT JOIN public.lots AS l
  ON sb.lot_id = l.id
LEFT JOIN public.handling_units AS hu
  ON sb.handling_unit_id = hu.id;

CREATE OR REPLACE VIEW public.v_open_documents AS
SELECT
  'receipt'::text AS doc_type,
  r.id,
  r.public_id,
  r.doc_no,
  r.warehouse_id,
  r.partner_id,
  r.flow,
  r.status,
  r.created_at,
  r.updated_at
FROM public.receipts AS r
WHERE r.status NOT IN ('completed', 'cancelled')
UNION ALL
SELECT
  'shipment'::text AS doc_type,
  s.id,
  s.public_id,
  s.doc_no,
  s.warehouse_id,
  s.partner_id,
  s.flow,
  s.status,
  s.created_at,
  s.updated_at
FROM public.shipments AS s
WHERE s.status NOT IN ('shipped', 'cancelled');

-- migrate:down
DROP VIEW IF EXISTS public.v_open_documents;
DROP VIEW IF EXISTS public.v_available_stock;

DROP TRIGGER IF EXISTS trg_audit_stock_reservations ON public.stock_reservations;
DROP TRIGGER IF EXISTS trg_audit_shipments ON public.shipments;
DROP TRIGGER IF EXISTS trg_audit_receipts ON public.receipts;
DROP FUNCTION IF EXISTS audit.log_row_change();
DROP TABLE IF EXISTS audit.change_log;

DROP TRIGGER IF EXISTS trg_shipments_record_status_event ON public.shipments;
DROP FUNCTION IF EXISTS ledger.record_shipment_status_event();
DROP TRIGGER IF EXISTS trg_receipts_record_status_event ON public.receipts;
DROP FUNCTION IF EXISTS ledger.record_receipt_status_event();
DROP TABLE IF EXISTS ledger.document_status_events;
DROP TABLE IF EXISTS ledger.stock_movements;

DROP FUNCTION IF EXISTS public.reserve_stock(bigint, bigint, numeric, bigint);
DROP TRIGGER IF EXISTS trg_stock_reservations_set_updated_at ON public.stock_reservations;
DROP TABLE IF EXISTS public.stock_reservations;

DROP TRIGGER IF EXISTS trg_stock_balances_check_location ON public.stock_balances;
DROP FUNCTION IF EXISTS public.check_stock_balance_location();
DROP TRIGGER IF EXISTS trg_stock_balances_set_updated_at ON public.stock_balances;
DROP TABLE IF EXISTS public.stock_balances;
