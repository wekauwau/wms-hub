-- squawk-ignore-file prefer-robust-stmts,require-concurrent-index-creation,ban-drop-table,ban-drop-function,ban-drop-constraint,prefer-bigint-over-int

-- migrate:up
SET lock_timeout = '1s';
SET statement_timeout = '5s';

-- ============================================================================
-- 1. Receipts (Inbound)
-- ============================================================================

CREATE TABLE public.receipts (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  doc_no text NOT NULL UNIQUE,
  external_ref text NULL,
  warehouse_id bigint NOT NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  partner_id bigint NOT NULL,
  partner_role text NOT NULL DEFAULT 'supplier',
  flow text NOT NULL,
  status text NOT NULL DEFAULT 'expected',
  expected_at timestamptz NULL,
  arrived_at timestamptz NULL,
  completed_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_receipts_id_flow UNIQUE (id, flow),
  CONSTRAINT ux_receipts_id_warehouse UNIQUE (id, warehouse_id),
  CONSTRAINT ck_receipts_doc_no_format CHECK (doc_no ~ '^RCV-[A-Z0-9_-]+$'),
  CONSTRAINT ck_receipts_partner_role CHECK (partner_role = 'supplier'),
  CONSTRAINT ck_receipts_flow CHECK (flow IN ('local', 'international')),
  CONSTRAINT ck_receipts_status CHECK (
    status IN ('expected', 'in_transit', 'arrived', 'receiving', 'completed', 'cancelled')
  ),
  CONSTRAINT fk_receipts_partner_role FOREIGN KEY (partner_id, partner_role)
  REFERENCES public.partner_roles (partner_id, role) ON DELETE RESTRICT
);

CREATE INDEX ix_receipts_warehouse_status
ON public.receipts (warehouse_id, status);

CREATE INDEX ix_receipts_partner_id
ON public.receipts (partner_id);

CREATE TRIGGER trg_receipts_set_updated_at
BEFORE UPDATE ON public.receipts
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.receipt_containers (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  receipt_id bigint NOT NULL REFERENCES public.receipts (id) ON DELETE CASCADE,
  container_no text NOT NULL,
  container_type text NOT NULL,
  seal_no text NULL,
  free_time_until date NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_receipt_containers_id_receipt UNIQUE (id, receipt_id),
  CONSTRAINT ux_receipt_containers_receipt_no UNIQUE (receipt_id, container_no),
  CONSTRAINT ck_receipt_containers_no CHECK (public.is_valid_container_no(container_no))
);

CREATE TRIGGER trg_receipt_containers_set_updated_at
BEFORE UPDATE ON public.receipt_containers
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.receipt_lines (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  receipt_id bigint NOT NULL REFERENCES public.receipts (id) ON DELETE CASCADE,
  line_no integer NOT NULL,
  item_id bigint NOT NULL REFERENCES public.items (id) ON DELETE RESTRICT,
  lot_id bigint NULL,
  container_id bigint NULL,
  expected_qty numeric(18, 4) NOT NULL,
  received_qty numeric(18, 4) NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_receipt_lines_receipt_line_no UNIQUE (receipt_id, line_no),
  CONSTRAINT ck_receipt_lines_line_no_positive CHECK (line_no > 0),
  CONSTRAINT ck_receipt_lines_expected_qty_positive CHECK (expected_qty > 0),
  CONSTRAINT ck_receipt_lines_received_qty_non_negative CHECK (received_qty >= 0),
  CONSTRAINT fk_receipt_lines_lot_item FOREIGN KEY (lot_id, item_id)
  REFERENCES public.lots (id, item_id) ON DELETE RESTRICT,
  CONSTRAINT fk_receipt_lines_same_receipt_container FOREIGN KEY (container_id, receipt_id)
  REFERENCES public.receipt_containers (id, receipt_id) ON DELETE RESTRICT
);

CREATE INDEX ix_receipt_lines_item_id
ON public.receipt_lines (item_id);

CREATE INDEX ix_receipt_lines_container_id
ON public.receipt_lines (container_id)
WHERE container_id IS NOT NULL;

CREATE TRIGGER trg_receipt_lines_set_updated_at
BEFORE UPDATE ON public.receipt_lines
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.receipt_local (
  receipt_id bigint PRIMARY KEY,
  flow text NOT NULL DEFAULT 'local',
  carrier_id bigint NULL,
  carrier_role text NULL DEFAULT 'carrier',
  truck_plate text NULL,
  driver_name text NULL,
  delivery_note_no text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_receipt_local_flow CHECK (flow = 'local'),
  CONSTRAINT ck_receipt_local_carrier_role CHECK (
    (carrier_id IS NULL AND carrier_role IS NULL)
    OR (carrier_id IS NOT NULL AND carrier_role = 'carrier')
  ),
  CONSTRAINT fk_receipt_local_receipt_flow FOREIGN KEY (receipt_id, flow)
  REFERENCES public.receipts (id, flow) ON DELETE CASCADE,
  CONSTRAINT fk_receipt_local_carrier_role FOREIGN KEY (carrier_id, carrier_role)
  REFERENCES public.partner_roles (partner_id, role) ON DELETE RESTRICT
);

CREATE TRIGGER trg_receipt_local_set_updated_at
BEFORE UPDATE ON public.receipt_local
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.receipt_international (
  receipt_id bigint PRIMARY KEY,
  flow text NOT NULL DEFAULT 'international',
  carrier_id bigint NULL,
  carrier_role text NULL DEFAULT 'carrier',
  bl_no text NULL,
  vessel_voyage text NULL,
  port_of_loading text NULL,
  port_of_discharge text NULL,
  etd_at timestamptz NULL,
  eta_at timestamptz NULL,
  customs_doc_no text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_receipt_international_flow CHECK (flow = 'international'),
  CONSTRAINT ck_receipt_international_carrier_role CHECK (
    (carrier_id IS NULL AND carrier_role IS NULL)
    OR (carrier_id IS NOT NULL AND carrier_role = 'carrier')
  ),
  CONSTRAINT fk_receipt_international_receipt_flow FOREIGN KEY (receipt_id, flow)
  REFERENCES public.receipts (id, flow) ON DELETE CASCADE,
  CONSTRAINT fk_receipt_international_carrier_role FOREIGN KEY (carrier_id, carrier_role)
  REFERENCES public.partner_roles (partner_id, role) ON DELETE RESTRICT
);

CREATE TRIGGER trg_receipt_international_set_updated_at
BEFORE UPDATE ON public.receipt_international
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- ============================================================================
-- 2. Shipments (Outbound)
-- ============================================================================

CREATE TABLE public.shipments (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  doc_no text NOT NULL UNIQUE,
  external_ref text NULL,
  warehouse_id bigint NOT NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  partner_id bigint NOT NULL,
  partner_role text NOT NULL DEFAULT 'customer',
  flow text NOT NULL,
  status text NOT NULL DEFAULT 'draft',
  planned_at timestamptz NULL,
  shipped_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_shipments_id_flow UNIQUE (id, flow),
  CONSTRAINT ux_shipments_id_warehouse UNIQUE (id, warehouse_id),
  CONSTRAINT ck_shipments_doc_no_format CHECK (doc_no ~ '^SHP-[A-Z0-9_-]+$'),
  CONSTRAINT ck_shipments_partner_role CHECK (partner_role = 'customer'),
  CONSTRAINT ck_shipments_flow CHECK (flow IN ('local', 'international')),
  CONSTRAINT ck_shipments_status CHECK (
    status IN ('draft', 'confirmed', 'picking', 'staged', 'shipped', 'cancelled')
  ),
  CONSTRAINT fk_shipments_partner_role FOREIGN KEY (partner_id, partner_role)
  REFERENCES public.partner_roles (partner_id, role) ON DELETE RESTRICT
);

CREATE INDEX ix_shipments_warehouse_status
ON public.shipments (warehouse_id, status);

CREATE INDEX ix_shipments_partner_id
ON public.shipments (partner_id);

CREATE TRIGGER trg_shipments_set_updated_at
BEFORE UPDATE ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.shipment_containers (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  shipment_id bigint NOT NULL REFERENCES public.shipments (id) ON DELETE CASCADE,
  container_no text NOT NULL,
  container_type text NOT NULL,
  seal_no text NULL,
  free_time_until date NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_shipment_containers_id_shipment UNIQUE (id, shipment_id),
  CONSTRAINT ux_shipment_containers_shipment_no UNIQUE (shipment_id, container_no),
  CONSTRAINT ck_shipment_containers_no CHECK (public.is_valid_container_no(container_no))
);

CREATE TRIGGER trg_shipment_containers_set_updated_at
BEFORE UPDATE ON public.shipment_containers
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.shipment_lines (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  shipment_id bigint NOT NULL REFERENCES public.shipments (id) ON DELETE CASCADE,
  line_no integer NOT NULL,
  item_id bigint NOT NULL REFERENCES public.items (id) ON DELETE RESTRICT,
  lot_id bigint NULL,
  container_id bigint NULL,
  ordered_qty numeric(18, 4) NOT NULL,
  picked_qty numeric(18, 4) NOT NULL DEFAULT 0,
  shipped_qty numeric(18, 4) NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_shipment_lines_shipment_line_no UNIQUE (shipment_id, line_no),
  CONSTRAINT ck_shipment_lines_line_no_positive CHECK (line_no > 0),
  CONSTRAINT ck_shipment_lines_ordered_qty_positive CHECK (ordered_qty > 0),
  CONSTRAINT ck_shipment_lines_picked_qty_non_negative CHECK (picked_qty >= 0),
  CONSTRAINT ck_shipment_lines_shipped_qty_non_negative CHECK (shipped_qty >= 0),
  CONSTRAINT ck_picked_qty CHECK (picked_qty <= ordered_qty),
  CONSTRAINT ck_shipped_qty CHECK (shipped_qty <= picked_qty),
  CONSTRAINT fk_shipment_lines_lot_item FOREIGN KEY (lot_id, item_id)
  REFERENCES public.lots (id, item_id) ON DELETE RESTRICT,
  CONSTRAINT fk_shipment_lines_same_shipment_container FOREIGN KEY (container_id, shipment_id)
  REFERENCES public.shipment_containers (id, shipment_id) ON DELETE RESTRICT
);

CREATE INDEX ix_shipment_lines_item_id
ON public.shipment_lines (item_id);

CREATE INDEX ix_shipment_lines_container_id
ON public.shipment_lines (container_id)
WHERE container_id IS NOT NULL;

CREATE TRIGGER trg_shipment_lines_set_updated_at
BEFORE UPDATE ON public.shipment_lines
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.shipment_local (
  shipment_id bigint PRIMARY KEY,
  flow text NOT NULL DEFAULT 'local',
  carrier_id bigint NULL,
  carrier_role text NULL DEFAULT 'carrier',
  truck_plate text NULL,
  driver_name text NULL,
  delivery_note_no text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_shipment_local_flow CHECK (flow = 'local'),
  CONSTRAINT ck_shipment_local_carrier_role CHECK (
    (carrier_id IS NULL AND carrier_role IS NULL)
    OR (carrier_id IS NOT NULL AND carrier_role = 'carrier')
  ),
  CONSTRAINT fk_shipment_local_shipment_flow FOREIGN KEY (shipment_id, flow)
  REFERENCES public.shipments (id, flow) ON DELETE CASCADE,
  CONSTRAINT fk_shipment_local_carrier_role FOREIGN KEY (carrier_id, carrier_role)
  REFERENCES public.partner_roles (partner_id, role) ON DELETE RESTRICT
);

CREATE TRIGGER trg_shipment_local_set_updated_at
BEFORE UPDATE ON public.shipment_local
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.shipment_international (
  shipment_id bigint PRIMARY KEY,
  flow text NOT NULL DEFAULT 'international',
  carrier_id bigint NULL,
  carrier_role text NULL DEFAULT 'carrier',
  bl_no text NULL,
  vessel_voyage text NULL,
  port_of_loading text NULL,
  port_of_discharge text NULL,
  etd_at timestamptz NULL,
  eta_at timestamptz NULL,
  customs_doc_no text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_shipment_international_flow CHECK (flow = 'international'),
  CONSTRAINT ck_shipment_international_carrier_role CHECK (
    (carrier_id IS NULL AND carrier_role IS NULL)
    OR (carrier_id IS NOT NULL AND carrier_role = 'carrier')
  ),
  CONSTRAINT fk_shipment_international_shipment_flow FOREIGN KEY (shipment_id, flow)
  REFERENCES public.shipments (id, flow) ON DELETE CASCADE,
  CONSTRAINT fk_shipment_international_carrier_role FOREIGN KEY (carrier_id, carrier_role)
  REFERENCES public.partner_roles (partner_id, role) ON DELETE RESTRICT
);

CREATE TRIGGER trg_shipment_international_set_updated_at
BEFORE UPDATE ON public.shipment_international
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- ============================================================================
-- 3. Warehouse Guard Triggers for Document Headers
-- ============================================================================

CREATE OR REPLACE FUNCTION public.check_document_warehouse()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_type public.location_type;
BEGIN
  SELECT type INTO v_type
    FROM public.locations
   WHERE id = NEW.warehouse_id;

  IF v_type IS DISTINCT FROM 'warehouse'::public.location_type THEN
    RAISE EXCEPTION '%.warehouse_id % must reference a warehouse location', TG_TABLE_NAME, NEW.warehouse_id
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_receipts_check_warehouse
BEFORE INSERT OR UPDATE OF warehouse_id ON public.receipts
FOR EACH ROW
EXECUTE FUNCTION public.check_document_warehouse();

CREATE TRIGGER trg_shipments_check_warehouse
BEFORE INSERT OR UPDATE OF warehouse_id ON public.shipments
FOR EACH ROW
EXECUTE FUNCTION public.check_document_warehouse();

-- migrate:down
DROP TRIGGER IF EXISTS trg_shipments_check_warehouse ON public.shipments;
DROP TRIGGER IF EXISTS trg_receipts_check_warehouse ON public.receipts;
DROP FUNCTION IF EXISTS public.check_document_warehouse();

DROP TRIGGER IF EXISTS trg_shipment_international_set_updated_at ON public.shipment_international;
DROP TABLE IF EXISTS public.shipment_international;

DROP TRIGGER IF EXISTS trg_shipment_local_set_updated_at ON public.shipment_local;
DROP TABLE IF EXISTS public.shipment_local;

DROP TRIGGER IF EXISTS trg_shipment_lines_set_updated_at ON public.shipment_lines;
DROP TABLE IF EXISTS public.shipment_lines;

DROP TRIGGER IF EXISTS trg_shipment_containers_set_updated_at ON public.shipment_containers;
DROP TABLE IF EXISTS public.shipment_containers;

DROP TRIGGER IF EXISTS trg_shipments_set_updated_at ON public.shipments;
DROP TABLE IF EXISTS public.shipments;

DROP TRIGGER IF EXISTS trg_receipt_international_set_updated_at ON public.receipt_international;
DROP TABLE IF EXISTS public.receipt_international;

DROP TRIGGER IF EXISTS trg_receipt_local_set_updated_at ON public.receipt_local;
DROP TABLE IF EXISTS public.receipt_local;

DROP TRIGGER IF EXISTS trg_receipt_lines_set_updated_at ON public.receipt_lines;
DROP TABLE IF EXISTS public.receipt_lines;

DROP TRIGGER IF EXISTS trg_receipt_containers_set_updated_at ON public.receipt_containers;
DROP TABLE IF EXISTS public.receipt_containers;

DROP TRIGGER IF EXISTS trg_receipts_set_updated_at ON public.receipts;
DROP TABLE IF EXISTS public.receipts;
