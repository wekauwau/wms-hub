-- squawk-ignore-file prefer-robust-stmts,require-concurrent-index-creation,ban-drop-table,ban-drop-function

-- migrate:up
SET lock_timeout = '1s';
SET statement_timeout = '5s';

-- ============================================================================
-- 1. Identity & RBAC
-- ============================================================================

CREATE TABLE public.users (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  email text NOT NULL,
  full_name text NOT NULL,
  is_active boolean NOT NULL DEFAULT TRUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz NULL,

  CONSTRAINT ck_users_email_lowercase CHECK (email = lower(btrim(email)) AND length(email) > 0)
);

CREATE UNIQUE INDEX ux_users_email_active
ON public.users (email)
WHERE deleted_at IS NULL;

CREATE TRIGGER trg_users_set_updated_at
BEFORE UPDATE ON public.users
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.roles (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code text NOT NULL UNIQUE,
  description text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_roles_code_format CHECK (code ~ '^[a-z0-9_]+$')
);

CREATE TRIGGER trg_roles_set_updated_at
BEFORE UPDATE ON public.roles
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.permissions (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code text NOT NULL UNIQUE,
  description text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.role_permissions (
  role_id bigint NOT NULL REFERENCES public.roles (id) ON DELETE RESTRICT,
  permission_id bigint NOT NULL REFERENCES public.permissions (id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT pk_role_permissions PRIMARY KEY (role_id, permission_id)
);

CREATE INDEX ix_role_permissions_permission_id
ON public.role_permissions (permission_id);

-- ============================================================================
-- 2. Locations (ltree hierarchy, no deleted_at, root warehouse_id sync)
-- ============================================================================

CREATE TABLE public.locations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  parent_id bigint NULL REFERENCES public.locations (id) ON DELETE NO ACTION,
  warehouse_id bigint NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  code text NOT NULL,
  path public.ltree NOT NULL,
  type public.location_type NOT NULL,
  purpose text NULL,
  is_active boolean NOT NULL DEFAULT TRUE,
  capacity numeric(18, 4) NULL,
  uom_id bigint NULL,
  address text NULL,
  description text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_locations_code_format CHECK (code ~ '^[A-Z0-9_]+$'),
  CONSTRAINT ck_locations_capacity_with_uom CHECK (
    (capacity IS NULL AND uom_id IS NULL)
    OR (capacity IS NOT NULL AND uom_id IS NOT NULL AND capacity > 0)
  ),
  CONSTRAINT ck_locations_root_is_warehouse CHECK (
    (parent_id IS NULL AND type = 'warehouse'::public.location_type)
    OR (parent_id IS NOT NULL AND type <> 'warehouse'::public.location_type)
  ),
  CONSTRAINT ck_locations_purpose_zone_only CHECK (
    purpose IS NULL OR type = 'zone'::public.location_type
  ),
  CONSTRAINT ck_locations_warehouse_only_fields CHECK (
    type = 'warehouse'::public.location_type
    OR (address IS NULL AND description IS NULL)
  )
);

CREATE UNIQUE INDEX ux_locations_path
ON public.locations (path);

CREATE INDEX ix_locations_path_gist
ON public.locations USING gist (path);

CREATE INDEX ix_locations_parent_id
ON public.locations (parent_id);

CREATE INDEX ix_locations_warehouse_id
ON public.locations (warehouse_id);

CREATE INDEX ix_locations_uom_id
ON public.locations (uom_id)
WHERE uom_id IS NOT NULL;

CREATE TRIGGER trg_locations_set_updated_at
BEFORE UPDATE ON public.locations
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- Hierarchy validation & path computation (BEFORE INSERT / UPDATE)
CREATE OR REPLACE FUNCTION public.set_location_path()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_parent_type        public.location_type;
  v_parent_path        public.ltree;
  v_parent_warehouse   bigint;
  v_self_label         public.ltree;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.type <> OLD.type THEN
    RAISE EXCEPTION 'location type is immutable'
      USING ERRCODE = 'check_violation',
            CONSTRAINT = 'ck_location_hierarchy';
  END IF;

  v_self_label := text2ltree(NEW.code);

  IF NEW.parent_id IS NULL THEN
    IF NEW.type <> 'warehouse'::public.location_type THEN
      RAISE EXCEPTION 'root location must be a warehouse'
        USING ERRCODE = 'check_violation',
              CONSTRAINT = 'ck_location_hierarchy';
    END IF;

    NEW.path := v_self_label;
    -- Temporarily NULL on INSERT until AFTER INSERT sync_root_warehouse_id sets NEW.id
    IF TG_OP = 'INSERT' THEN
      NEW.warehouse_id := NULL;
    ELSE
      NEW.warehouse_id := NEW.id;
    END IF;
    RETURN NEW;
  END IF;

  -- Lock parent FOR SHARE to prevent races with concurrent renames/moves
  SELECT type, path, warehouse_id
    INTO v_parent_type, v_parent_path, v_parent_warehouse
    FROM public.locations
   WHERE id = NEW.parent_id
     FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'parent location % does not exist', NEW.parent_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  IF NEW.id IS NOT NULL AND NEW.parent_id = NEW.id THEN
    RAISE EXCEPTION 'location cannot be its own parent'
      USING ERRCODE = 'check_violation',
            CONSTRAINT = 'ck_location_hierarchy';
  END IF;

  -- Monotonic enum order check + zone-under-warehouse rule
  IF enum_range(NULL::public.location_type) IS NOT NULL THEN
    IF array_position(enum_range(NULL::public.location_type), NEW.type)
       <= array_position(enum_range(NULL::public.location_type), v_parent_type) THEN
      RAISE EXCEPTION 'child location type % cannot follow parent type %', NEW.type, v_parent_type
        USING ERRCODE = 'check_violation',
              CONSTRAINT = 'ck_location_hierarchy';
    END IF;
  END IF;

  IF v_parent_type = 'warehouse'::public.location_type
     AND NEW.type <> 'zone'::public.location_type THEN
    RAISE EXCEPTION 'only zones may sit directly under a warehouse'
      USING ERRCODE = 'check_violation',
            CONSTRAINT = 'ck_location_hierarchy';
  END IF;

  NEW.path := v_parent_path || v_self_label;
  NEW.warehouse_id := v_parent_warehouse;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_locations_set_path
BEFORE INSERT OR UPDATE OF parent_id, code, type ON public.locations
FOR EACH ROW
EXECUTE FUNCTION public.set_location_path();

-- Backfill root warehouse self-reference once identity id is assigned
CREATE OR REPLACE FUNCTION public.sync_root_warehouse_id()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.parent_id IS NULL AND NEW.type = 'warehouse'::public.location_type THEN
    UPDATE public.locations
       SET warehouse_id = NEW.id
     WHERE id = NEW.id
       AND warehouse_id IS DISTINCT FROM NEW.id;
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_locations_sync_root_warehouse
AFTER INSERT ON public.locations
FOR EACH ROW
WHEN (new.parent_id IS NULL AND new.type = 'warehouse'::public.location_type)
EXECUTE FUNCTION public.sync_root_warehouse_id();

-- Propagate subtree path & warehouse_id in one statement on rename/move
CREATE OR REPLACE FUNCTION public.propagate_location_path()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE public.locations AS child
     SET path = NEW.path || subpath(child.path, nlevel(OLD.path)),
         warehouse_id = NEW.warehouse_id
   WHERE child.id <> NEW.id
     AND child.path <@ OLD.path;

  RETURN NULL;
END;
$$;

CREATE TRIGGER trg_locations_propagate_path
AFTER UPDATE ON public.locations
FOR EACH ROW
WHEN (
  pg_trigger_depth() = 0
  AND (new.path IS DISTINCT FROM old.path OR new.warehouse_id IS DISTINCT FROM old.warehouse_id)
)
EXECUTE FUNCTION public.propagate_location_path();

-- ============================================================================
-- 3. User Roles (warehouse-scoped or global via NULLS NOT DISTINCT)
-- ============================================================================

CREATE TABLE public.user_roles (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  user_id bigint NOT NULL REFERENCES public.users (id) ON DELETE CASCADE,
  role_id bigint NOT NULL REFERENCES public.roles (id) ON DELETE RESTRICT,
  warehouse_id bigint NULL REFERENCES public.locations (id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_user_roles_grant UNIQUE NULLS NOT DISTINCT (user_id, role_id, warehouse_id)
);

CREATE INDEX ix_user_roles_role_id
ON public.user_roles (role_id);

CREATE INDEX ix_user_roles_warehouse_id
ON public.user_roles (warehouse_id)
WHERE warehouse_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.check_user_role_warehouse()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_type public.location_type;
BEGIN
  IF NEW.warehouse_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT type INTO v_type
    FROM public.locations
   WHERE id = NEW.warehouse_id;

  IF v_type IS DISTINCT FROM 'warehouse'::public.location_type THEN
    RAISE EXCEPTION 'user_roles.warehouse_id % must reference a warehouse location', NEW.warehouse_id
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_user_roles_check_warehouse
BEFORE INSERT OR UPDATE OF warehouse_id ON public.user_roles
FOR EACH ROW
EXECUTE FUNCTION public.check_user_role_warehouse();

-- ============================================================================
-- 4. Permission Helper (replaces Step 6 stub with warehouse + soft-delete checks)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.user_has_permission(
  p_user_id bigint,
  p_permission text,
  p_warehouse_id bigint DEFAULT NULL
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.users AS u
    INNER JOIN public.user_roles AS ur
      ON ur.user_id = u.id
    INNER JOIN public.role_permissions AS rp
      ON rp.role_id = ur.role_id
    INNER JOIN public.permissions AS p
      ON p.id = rp.permission_id
    WHERE u.id = p_user_id
      AND u.is_active
      AND u.deleted_at IS NULL
      AND p.code = p_permission
      AND (
        ur.warehouse_id IS NULL
        OR (p_warehouse_id IS NOT NULL AND ur.warehouse_id = p_warehouse_id)
      )
  );
$$;

-- migrate:down

DROP FUNCTION IF EXISTS public.user_has_permission(bigint, text, bigint);
DROP TRIGGER IF EXISTS trg_user_roles_check_warehouse ON public.user_roles;
DROP FUNCTION IF EXISTS public.check_user_role_warehouse();
DROP TABLE IF EXISTS public.user_roles;

DROP TRIGGER IF EXISTS trg_locations_propagate_path ON public.locations;
DROP FUNCTION IF EXISTS public.propagate_location_path();
DROP TRIGGER IF EXISTS trg_locations_sync_root_warehouse ON public.locations;
DROP FUNCTION IF EXISTS public.sync_root_warehouse_id();
DROP TRIGGER IF EXISTS trg_locations_set_path ON public.locations;
DROP FUNCTION IF EXISTS public.set_location_path();
DROP TABLE IF EXISTS public.locations;

DROP TABLE IF EXISTS public.role_permissions;
DROP TABLE IF EXISTS public.permissions;
DROP TRIGGER IF EXISTS trg_roles_set_updated_at ON public.roles;
DROP TABLE IF EXISTS public.roles;

DROP TRIGGER IF EXISTS trg_users_set_updated_at ON public.users;
DROP TABLE IF EXISTS public.users;
