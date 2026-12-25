\restrict dbmate

-- Dumped from database version 19.0 (Debian 19.0-2.pgdg13+1)
-- Dumped by pg_dump version 19.0 (Debian 19.0-2.pgdg13+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', FALSE);
SET check_function_bodies = FALSE;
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


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
  version character varying NOT NULL
);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- PostgreSQL database dump complete
--

\unrestrict dbmate


--
-- Dbmate schema migrations
--

INSERT INTO public.schema_migrations (version) VALUES
  ('20261224091007'),
  ('20261224210108');
