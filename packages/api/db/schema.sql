\restrict dbmate

-- Dumped from database version 19.0 (Debian 19.0-2.pgdg13+1)
-- Dumped by pg_dump version 19.0 (Debian 19.0-2.pgdg13+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: audit; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA audit;


--
-- Name: ledger; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA ledger;


--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

-- *not* creating schema, since initdb creates it


--
-- Name: ltree; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS ltree WITH SCHEMA public;


--
-- Name: EXTENSION ltree; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION ltree IS 'data type for hierarchical tree-like structures';


--
-- Name: document_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.document_status AS ENUM (
    'draft',
    'submitted',
    'approved',
    'in_progress',
    'completed',
    'cancelled'
);


--
-- Name: handling_unit_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.handling_unit_type AS ENUM (
    'pallet',
    'carton',
    'crate',
    'tote',
    'roll',
    'loose'
);


--
-- Name: location_type; Type: TYPE; Schema: public; Owner: -
--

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


--
-- Name: movement_reason; Type: TYPE; Schema: public; Owner: -
--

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


--
-- Name: check_user_role_warehouse(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_user_role_warehouse() RETURNS trigger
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


--
-- Name: compute_location_path(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.compute_location_path(p_location_id uuid, p_parent_id uuid) RETURNS public.ltree
    LANGUAGE plpgsql STABLE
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


--
-- Name: current_actor_id(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.current_actor_id() RETURNS uuid
    LANGUAGE plpgsql STABLE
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


--
-- Name: forbid_modification(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.forbid_modification() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  RAISE EXCEPTION '% is append-only; % is not allowed', TG_TABLE_NAME, TG_OP
    USING ERRCODE = 'object_not_in_prerequisite_state';
END;
$$;


--
-- Name: is_valid_container_no(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_valid_container_no(p_container_no text) RETURNS boolean
    LANGUAGE plpgsql IMMUTABLE
    AS $_$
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
$_$;


--
-- Name: propagate_location_path(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.propagate_location_path() RETURNS trigger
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


--
-- Name: set_location_path(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_location_path() RETURNS trigger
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


--
-- Name: set_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;


--
-- Name: sync_location_hierarchy(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_location_hierarchy() RETURNS trigger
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


--
-- Name: sync_root_warehouse_id(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_root_warehouse_id() RETURNS trigger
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


--
-- Name: user_has_permission(bigint, text, bigint); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.user_has_permission(p_user_id bigint, p_permission text, p_warehouse_id bigint DEFAULT NULL::bigint) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public'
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


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: locations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.locations (
    id bigint NOT NULL,
    public_id uuid DEFAULT uuidv7() NOT NULL,
    parent_id bigint,
    warehouse_id bigint,
    code text NOT NULL,
    path public.ltree NOT NULL,
    type public.location_type NOT NULL,
    purpose text,
    is_active boolean DEFAULT true NOT NULL,
    capacity numeric(18,4),
    uom_id bigint,
    address text,
    description text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_locations_capacity_with_uom CHECK ((((capacity IS NULL) AND (uom_id IS NULL)) OR ((capacity IS NOT NULL) AND (uom_id IS NOT NULL) AND (capacity > (0)::numeric)))),
    CONSTRAINT ck_locations_code_format CHECK ((code ~ '^[A-Z0-9_]+$'::text)),
    CONSTRAINT ck_locations_purpose_zone_only CHECK (((purpose IS NULL) OR (type = 'zone'::public.location_type))),
    CONSTRAINT ck_locations_root_is_warehouse CHECK ((((parent_id IS NULL) AND (type = 'warehouse'::public.location_type)) OR ((parent_id IS NOT NULL) AND (type <> 'warehouse'::public.location_type)))),
    CONSTRAINT ck_locations_warehouse_only_fields CHECK (((type = 'warehouse'::public.location_type) OR ((address IS NULL) AND (description IS NULL))))
);


--
-- Name: locations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.locations ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.locations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.permissions (
    id bigint NOT NULL,
    code text NOT NULL,
    description text DEFAULT ''::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: permissions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.permissions ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.permissions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: role_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.role_permissions (
    role_id bigint NOT NULL,
    permission_id bigint NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.roles (
    id bigint NOT NULL,
    code text NOT NULL,
    description text DEFAULT ''::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ck_roles_code_format CHECK ((code ~ '^[a-z0-9_]+$'::text))
);


--
-- Name: roles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.roles ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.roles_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: user_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_roles (
    id bigint NOT NULL,
    public_id uuid DEFAULT uuidv7() NOT NULL,
    user_id bigint NOT NULL,
    role_id bigint NOT NULL,
    warehouse_id bigint,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: user_roles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.user_roles ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.user_roles_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id bigint NOT NULL,
    public_id uuid DEFAULT uuidv7() NOT NULL,
    email text NOT NULL,
    full_name text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    CONSTRAINT ck_users_email_lowercase CHECK (((email = lower(btrim(email))) AND (length(email) > 0)))
);


--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.users ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.users_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: locations locations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.locations
    ADD CONSTRAINT locations_pkey PRIMARY KEY (id);


--
-- Name: locations locations_public_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.locations
    ADD CONSTRAINT locations_public_id_key UNIQUE (public_id);


--
-- Name: permissions permissions_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_code_key UNIQUE (code);


--
-- Name: permissions permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_pkey PRIMARY KEY (id);


--
-- Name: role_permissions pk_role_permissions; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT pk_role_permissions PRIMARY KEY (role_id, permission_id);


--
-- Name: roles roles_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_code_key UNIQUE (code);


--
-- Name: roles roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: user_roles user_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_pkey PRIMARY KEY (id);


--
-- Name: user_roles user_roles_public_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_public_id_key UNIQUE (public_id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: users users_public_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_public_id_key UNIQUE (public_id);


--
-- Name: user_roles ux_user_roles_grant; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT ux_user_roles_grant UNIQUE NULLS NOT DISTINCT (user_id, role_id, warehouse_id);


--
-- Name: ix_locations_parent_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_locations_parent_id ON public.locations USING btree (parent_id);


--
-- Name: ix_locations_path_gist; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_locations_path_gist ON public.locations USING gist (path);


--
-- Name: ix_locations_uom_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_locations_uom_id ON public.locations USING btree (uom_id) WHERE (uom_id IS NOT NULL);


--
-- Name: ix_locations_warehouse_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_locations_warehouse_id ON public.locations USING btree (warehouse_id);


--
-- Name: ix_role_permissions_permission_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_role_permissions_permission_id ON public.role_permissions USING btree (permission_id);


--
-- Name: ix_user_roles_role_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_user_roles_role_id ON public.user_roles USING btree (role_id);


--
-- Name: ix_user_roles_warehouse_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ix_user_roles_warehouse_id ON public.user_roles USING btree (warehouse_id) WHERE (warehouse_id IS NOT NULL);


--
-- Name: ux_locations_path; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_locations_path ON public.locations USING btree (path);


--
-- Name: ux_users_email_active; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ux_users_email_active ON public.users USING btree (email) WHERE (deleted_at IS NULL);


--
-- Name: locations trg_locations_propagate_path; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_locations_propagate_path AFTER UPDATE ON public.locations FOR EACH ROW WHEN (((pg_trigger_depth() = 0) AND ((new.path IS DISTINCT FROM old.path) OR (new.warehouse_id IS DISTINCT FROM old.warehouse_id)))) EXECUTE FUNCTION public.propagate_location_path();


--
-- Name: locations trg_locations_set_path; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_locations_set_path BEFORE INSERT OR UPDATE OF parent_id, code, type ON public.locations FOR EACH ROW EXECUTE FUNCTION public.set_location_path();


--
-- Name: locations trg_locations_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_locations_set_updated_at BEFORE UPDATE ON public.locations FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: locations trg_locations_sync_root_warehouse; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_locations_sync_root_warehouse AFTER INSERT ON public.locations FOR EACH ROW WHEN (((new.parent_id IS NULL) AND (new.type = 'warehouse'::public.location_type))) EXECUTE FUNCTION public.sync_root_warehouse_id();


--
-- Name: roles trg_roles_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_roles_set_updated_at BEFORE UPDATE ON public.roles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: user_roles trg_user_roles_check_warehouse; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_user_roles_check_warehouse BEFORE INSERT OR UPDATE OF warehouse_id ON public.user_roles FOR EACH ROW EXECUTE FUNCTION public.check_user_role_warehouse();


--
-- Name: users trg_users_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_users_set_updated_at BEFORE UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: locations locations_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.locations
    ADD CONSTRAINT locations_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES public.locations(id);


--
-- Name: locations locations_warehouse_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.locations
    ADD CONSTRAINT locations_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES public.locations(id) ON DELETE RESTRICT;


--
-- Name: role_permissions role_permissions_permission_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_permission_id_fkey FOREIGN KEY (permission_id) REFERENCES public.permissions(id) ON DELETE RESTRICT;


--
-- Name: role_permissions role_permissions_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id) ON DELETE RESTRICT;


--
-- Name: user_roles user_roles_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id) ON DELETE RESTRICT;


--
-- Name: user_roles user_roles_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_roles user_roles_warehouse_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES public.locations(id) ON DELETE RESTRICT;


--
-- PostgreSQL database dump complete
--

\unrestrict dbmate


--
-- Dbmate schema migrations
--

INSERT INTO public.schema_migrations (version) VALUES
    ('20261224091007'),
    ('20261224210108'),
    ('20261225191010');
