-- squawk-ignore-file prefer-robust-stmts,require-concurrent-index-creation,constraint-missing-not-valid,adding-foreign-key-constraint,ban-drop-table,ban-drop-function,ban-drop-constraint

-- migrate:up
SET lock_timeout = '1s';
SET statement_timeout = '5s';

-- ============================================================================
-- 1. Units of Measure (UoMs)
-- ============================================================================

CREATE TABLE public.uoms (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code text NOT NULL UNIQUE,
  name text NOT NULL,
  dimension text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_uoms_code_format CHECK (code ~ '^[A-Z0-9_]+$'),
  CONSTRAINT ck_uoms_dimension_value CHECK (
    dimension IN ('count', 'weight', 'volume', 'length', 'area')
  )
);

CREATE TRIGGER trg_uoms_set_updated_at
BEFORE UPDATE ON public.uoms
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- Wire deferred uom_id FK on locations from Step 7
ALTER TABLE public.locations
ADD CONSTRAINT fk_locations_uom
FOREIGN KEY (uom_id) REFERENCES public.uoms (id) ON DELETE RESTRICT;

-- ============================================================================
-- 2. Items & Item UoM Conversions
-- ============================================================================

CREATE TABLE public.items (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  sku text NOT NULL UNIQUE,
  name text NOT NULL,
  tracking_mode text NOT NULL DEFAULT 'none',
  base_uom_id bigint NOT NULL REFERENCES public.uoms (id) ON DELETE RESTRICT,
  is_active boolean NOT NULL DEFAULT TRUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_items_sku_format CHECK (sku ~ '^[A-Z0-9._-]+$'),
  CONSTRAINT ck_items_tracking_mode CHECK (tracking_mode IN ('none', 'lot', 'serial'))
);

CREATE INDEX ix_items_base_uom_id
ON public.items (base_uom_id);

CREATE TRIGGER trg_items_set_updated_at
BEFORE UPDATE ON public.items
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.item_uoms (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  item_id bigint NOT NULL REFERENCES public.items (id) ON DELETE CASCADE,
  uom_id bigint NOT NULL REFERENCES public.uoms (id) ON DELETE RESTRICT,
  to_base_factor numeric(18, 6) NOT NULL,
  is_base boolean NOT NULL DEFAULT FALSE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_item_uoms_item_uom UNIQUE (item_id, uom_id),
  CONSTRAINT ck_item_uoms_factor_positive CHECK (to_base_factor > 0)
);

CREATE UNIQUE INDEX ux_item_uoms_single_base
ON public.item_uoms (item_id)
WHERE is_base;

CREATE INDEX ix_item_uoms_uom_id
ON public.item_uoms (uom_id);

CREATE TRIGGER trg_item_uoms_set_updated_at
BEFORE UPDATE ON public.item_uoms
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- ============================================================================
-- 3. Lots & Serials (composite keys enable (lot_id, item_id) / (serial_id, item_id) FKs)
-- ============================================================================

CREATE TABLE public.lots (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  item_id bigint NOT NULL REFERENCES public.items (id) ON DELETE RESTRICT,
  lot_code text NOT NULL,
  manufactured_at date NULL,
  expires_at date NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_lots_id_item UNIQUE (id, item_id),
  CONSTRAINT ux_lots_item_code UNIQUE (item_id, lot_code),
  CONSTRAINT ck_lots_expiry_order CHECK (
    expires_at IS NULL OR manufactured_at IS NULL OR expires_at >= manufactured_at
  )
);

CREATE TRIGGER trg_lots_set_updated_at
BEFORE UPDATE ON public.lots
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.handling_units (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  warehouse_id bigint NOT NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  code text NOT NULL,
  type public.handling_unit_type NOT NULL,
  status text NOT NULL DEFAULT 'active',
  location_id bigint NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_handling_units_id_warehouse UNIQUE (id, warehouse_id),
  CONSTRAINT ux_handling_units_warehouse_code UNIQUE (warehouse_id, code),
  CONSTRAINT ck_handling_units_status CHECK (status IN ('active', 'closed', 'retired'))
);

CREATE INDEX ix_handling_units_location_id
ON public.handling_units (location_id)
WHERE location_id IS NOT NULL;

CREATE TRIGGER trg_handling_units_set_updated_at
BEFORE UPDATE ON public.handling_units
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.item_serials (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  item_id bigint NOT NULL REFERENCES public.items (id) ON DELETE RESTRICT,
  lot_id bigint NULL,
  serial_no text NOT NULL,
  status text NOT NULL DEFAULT 'available',
  warehouse_id bigint NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  location_id bigint NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  handling_unit_id bigint NULL REFERENCES public.handling_units (id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_item_serials_id_item UNIQUE (id, item_id),
  CONSTRAINT ux_item_serials_item_serial UNIQUE (item_id, serial_no),
  CONSTRAINT fk_item_serials_lot_same_item FOREIGN KEY (lot_id, item_id)
  REFERENCES public.lots (id, item_id) ON DELETE RESTRICT,
  CONSTRAINT ck_item_serials_status CHECK (
    status IN ('available', 'reserved', 'shipped', 'damaged', 'returned')
  )
);

CREATE INDEX ix_item_serials_lot_id
ON public.item_serials (lot_id)
WHERE lot_id IS NOT NULL;

CREATE INDEX ix_item_serials_location_id
ON public.item_serials (location_id)
WHERE location_id IS NOT NULL;

CREATE INDEX ix_item_serials_handling_unit_id
ON public.item_serials (handling_unit_id)
WHERE handling_unit_id IS NOT NULL;

CREATE TRIGGER trg_item_serials_set_updated_at
BEFORE UPDATE ON public.item_serials
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- ============================================================================
-- 4. Partners & Partner Roles
-- ============================================================================

CREATE TABLE public.partners (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  code text NOT NULL UNIQUE,
  name text NOT NULL,
  is_active boolean NOT NULL DEFAULT TRUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_partners_code_format CHECK (code ~ '^[A-Z0-9_-]+$')
);

CREATE TRIGGER trg_partners_set_updated_at
BEFORE UPDATE ON public.partners
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.partner_roles (
  partner_id bigint NOT NULL REFERENCES public.partners (id) ON DELETE CASCADE,
  role text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT pk_partner_roles PRIMARY KEY (partner_id, role),
  CONSTRAINT ck_partner_roles_role CHECK (role IN ('supplier', 'customer', 'carrier'))
);

-- ============================================================================
-- 5. Tracking Mode & Warehouse Guard Triggers
-- ============================================================================

CREATE OR REPLACE FUNCTION public.enforce_lot_item_tracking()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_mode text;
BEGIN
  SELECT tracking_mode INTO v_mode
    FROM public.items
   WHERE id = NEW.item_id;

  IF v_mode IS DISTINCT FROM 'lot' THEN
    RAISE EXCEPTION 'item % uses tracking_mode %, cannot create lots', NEW.item_id, v_mode
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_lots_enforce_tracking
BEFORE INSERT OR UPDATE OF item_id ON public.lots
FOR EACH ROW
EXECUTE FUNCTION public.enforce_lot_item_tracking();

CREATE OR REPLACE FUNCTION public.enforce_serial_item_tracking()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_mode text;
BEGIN
  SELECT tracking_mode INTO v_mode
    FROM public.items
   WHERE id = NEW.item_id;

  IF v_mode IS DISTINCT FROM 'serial' THEN
    RAISE EXCEPTION 'item % uses tracking_mode %, cannot create serials', NEW.item_id, v_mode
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_item_serials_enforce_tracking
BEFORE INSERT OR UPDATE OF item_id ON public.item_serials
FOR EACH ROW
EXECUTE FUNCTION public.enforce_serial_item_tracking();

CREATE OR REPLACE FUNCTION public.check_handling_unit_warehouse()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_type public.location_type;
  v_loc_wh bigint;
BEGIN
  SELECT type INTO v_type
    FROM public.locations
   WHERE id = NEW.warehouse_id;

  IF v_type IS DISTINCT FROM 'warehouse'::public.location_type THEN
    RAISE EXCEPTION 'handling_units.warehouse_id % must reference a warehouse location', NEW.warehouse_id
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.location_id IS NOT NULL THEN
    SELECT warehouse_id INTO v_loc_wh
      FROM public.locations
     WHERE id = NEW.location_id;

    IF v_loc_wh IS DISTINCT FROM NEW.warehouse_id THEN
      RAISE EXCEPTION 'handling_units.location_id % does not belong to warehouse %', NEW.location_id, NEW.warehouse_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_handling_units_check_warehouse
BEFORE INSERT OR UPDATE OF warehouse_id, location_id ON public.handling_units
FOR EACH ROW
EXECUTE FUNCTION public.check_handling_unit_warehouse();

-- migrate:down

DROP TRIGGER IF EXISTS trg_handling_units_check_warehouse ON public.handling_units;
DROP FUNCTION IF EXISTS public.check_handling_unit_warehouse();

DROP TRIGGER IF EXISTS trg_item_serials_enforce_tracking ON public.item_serials;
DROP FUNCTION IF EXISTS public.enforce_serial_item_tracking();

DROP TRIGGER IF EXISTS trg_lots_enforce_tracking ON public.lots;
DROP FUNCTION IF EXISTS public.enforce_lot_item_tracking();

DROP TABLE IF EXISTS public.partner_roles;
DROP TRIGGER IF EXISTS trg_partners_set_updated_at ON public.partners;
DROP TABLE IF EXISTS public.partners;

DROP TRIGGER IF EXISTS trg_item_serials_set_updated_at ON public.item_serials;
DROP TABLE IF EXISTS public.item_serials;

DROP TRIGGER IF EXISTS trg_handling_units_set_updated_at ON public.handling_units;
DROP TABLE IF EXISTS public.handling_units;

DROP TRIGGER IF EXISTS trg_lots_set_updated_at ON public.lots;
DROP TABLE IF EXISTS public.lots;

DROP TRIGGER IF EXISTS trg_item_uoms_set_updated_at ON public.item_uoms;
DROP TABLE IF EXISTS public.item_uoms;

DROP TRIGGER IF EXISTS trg_items_set_updated_at ON public.items;
DROP TABLE IF EXISTS public.items;

ALTER TABLE public.locations
DROP CONSTRAINT IF EXISTS fk_locations_uom;

DROP TRIGGER IF EXISTS trg_uoms_set_updated_at ON public.uoms;
DROP TABLE IF EXISTS public.uoms;
