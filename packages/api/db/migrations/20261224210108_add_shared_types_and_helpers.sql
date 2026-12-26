-- squawk-ignore-file ban-drop-function,ban-drop-type

-- migrate:up
SET lock_timeout = '1s';
SET statement_timeout = '5s';

-- Shared domain enums
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'location_type' AND typnamespace = 'public'::regnamespace) THEN
    CREATE TYPE public.location_type AS ENUM (
      'warehouse',
      'zone',
      'aisle',
      'rack',
      'bin',
      'staging',
      'dock',
      'quarantine'
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'handling_unit_type' AND typnamespace = 'public'::regnamespace) THEN
    CREATE TYPE public.handling_unit_type AS ENUM (
      'pallet',
      'carton',
      'crate',
      'tote',
      'roll',
      'loose'
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'document_status' AND typnamespace = 'public'::regnamespace) THEN
    CREATE TYPE public.document_status AS ENUM (
      'draft',
      'submitted',
      'approved',
      'in_progress',
      'completed',
      'cancelled'
    );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'movement_reason' AND typnamespace = 'public'::regnamespace) THEN
    CREATE TYPE public.movement_reason AS ENUM (
      'receipt',
      'putaway',
      'transfer',
      'pick',
      'pack',
      'shipment',
      'adjustment',
      'cycle_count',
      'return',
      'quarantine'
    );
  END IF;
END
$$;

-- Touch updated_at on row updates
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

-- Read session-scoped actor ID set by the API layer (returns NULL if unset/invalid)
CREATE OR REPLACE FUNCTION public.current_actor_id()
RETURNS uuid
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_raw text;
BEGIN
  v_raw := nullif(current_setting('app.current_actor_id', true), '');
  IF v_raw IS NULL THEN
    RETURN NULL;
  END IF;
  RETURN v_raw::uuid;
EXCEPTION
  WHEN invalid_text_representation THEN
    RETURN NULL;
END;
$$;

-- Block UPDATE/DELETE on immutable/append-only tables
CREATE OR REPLACE FUNCTION public.forbid_modification()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  RAISE EXCEPTION '% is append-only; % is not allowed', TG_TABLE_NAME, TG_OP
    USING ERRCODE = 'object_not_in_prerequisite_state';
END;
$$;

-- Validate ISO 6346 container number format + check digit (4 letters + 6 digits + 1 check digit)
CREATE OR REPLACE FUNCTION public.is_valid_container_no(p_container_no text)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
  v_norm text;
  v_code int;
  v_sum int := 0;
  v_weight int;
  v_idx int;
  v_ch text;
  v_check int;
BEGIN
  IF p_container_no IS NULL THEN
    RETURN false;
  END IF;

  v_norm := upper(regexp_replace(btrim(p_container_no), '\s+', '', 'g'));
  IF v_norm !~ '^[A-Z]{4}[0-9]{7}$' THEN
    RETURN false;
  END IF;

  FOR v_idx IN 1..10 LOOP
    v_ch := substr(v_norm, v_idx, 1);
    IF v_idx <= 4 THEN
      v_code := ascii(v_ch) - ascii('A') + 10;
      -- ISO 6346 skips multiples of 11 (11, 22, 33)
      IF v_code >= 11 THEN v_code := v_code + 1; END IF;
      IF v_code >= 23 THEN v_code := v_code + 1; END IF;
      IF v_code >= 35 THEN v_code := v_code + 1; END IF;
    ELSE
      v_code := v_ch::int;
    END IF;

    v_weight := (1 << (v_idx - 1));
    v_sum := v_sum + (v_code * v_weight);
  END LOOP;

  v_check := (v_sum % 11) % 10;
  RETURN v_check = substr(v_norm, 11, 1)::int;
END;
$$;

-- Location ltree path & root warehouse_id sync helpers (attached to public.locations in Step 7)
CREATE OR REPLACE FUNCTION public.compute_location_path(
  p_location_id uuid,
  p_parent_id uuid
)
RETURNS public.ltree
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_self_label text;
  v_parent_path public.ltree;
BEGIN
  v_self_label := 'loc_' || replace(p_location_id::text, '-', '_');
  IF p_parent_id IS NULL THEN
    RETURN v_self_label::public.ltree;
  END IF;

  SELECT path INTO v_parent_path
  FROM public.locations
  WHERE id = p_parent_id;

  IF v_parent_path IS NULL THEN
    RETURN v_self_label::public.ltree;
  END IF;

  RETURN v_parent_path || v_self_label::public.ltree;
END;
$$;

CREATE OR REPLACE FUNCTION public.sync_location_hierarchy()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_parent_warehouse_id uuid;
BEGIN
  NEW.path := public.compute_location_path(NEW.id, NEW.parent_id);

  IF NEW.location_type = 'warehouse'::public.location_type THEN
    NEW.warehouse_id := NEW.id;
  ELSIF NEW.parent_id IS NOT NULL THEN
    SELECT warehouse_id INTO v_parent_warehouse_id
    FROM public.locations
    WHERE id = NEW.parent_id;
    NEW.warehouse_id := v_parent_warehouse_id;
  END IF;

  RETURN NEW;
END;
$$;

-- migrate:down

DROP FUNCTION IF EXISTS public.sync_location_hierarchy();
DROP FUNCTION IF EXISTS public.compute_location_path(uuid, uuid);
DROP FUNCTION IF EXISTS public.is_valid_container_no(text);
DROP FUNCTION IF EXISTS public.forbid_modification();
DROP FUNCTION IF EXISTS public.current_actor_id();
DROP FUNCTION IF EXISTS public.set_updated_at();

DROP TYPE IF EXISTS public.movement_reason;
DROP TYPE IF EXISTS public.document_status;
DROP TYPE IF EXISTS public.handling_unit_type;
DROP TYPE IF EXISTS public.location_type;
