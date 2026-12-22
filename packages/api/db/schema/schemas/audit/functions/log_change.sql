-- atlas:import ../audit.sql
-- atlas:import ../../public/functions/current_actor_id.sql

-- NOTE: generic row audit, attached in audit/triggers.sql.
-- Trigger arguments = columns to leave out of old/new (secrets, derived columns).
-- `updated_at` is always left out. UPDATE rows only carry the columns that changed,
-- and an UPDATE that changed nothing else is not logged.
-- row_key = business key snapshot (path > code > sku > email > name): locations are
-- hard-deleted, the snapshot keeps the history readable afterwards.
-- SECURITY DEFINER: wms_app can only read audit.change_log, not forge entries.
CREATE OR REPLACE FUNCTION audit.log_change()
RETURNS trigger AS $$
DECLARE
  v_excluded text[] := ARRAY['updated_at'] || TG_ARGV;
  v_full jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
  v_old jsonb;
  v_new jsonb;
  v_changed_old jsonb;
  v_changed_new jsonb;
BEGIN
  IF TG_OP <> 'DELETE' THEN
    v_new := to_jsonb(NEW) - v_excluded;
  END IF;
  IF TG_OP <> 'INSERT' THEN
    v_old := to_jsonb(OLD) - v_excluded;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    SELECT jsonb_object_agg(n.key, n.value), jsonb_object_agg(n.key, v_old -> n.key)
    INTO v_changed_new, v_changed_old
    FROM jsonb_each(v_new) n
    WHERE v_old -> n.key IS DISTINCT FROM n.value;

    IF v_changed_new IS NULL THEN
      RETURN NULL;
    END IF;
    v_new := v_changed_new;
    v_old := v_changed_old;
  END IF;

  INSERT INTO audit.change_log (table_name, action, row_id, row_public_id, row_key, old_data, new_data, actor_id)
  VALUES (
    TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
    lower(TG_OP),
    (v_full ->> 'id')::bigint,
    (v_full ->> 'public_id')::uuid,
    coalesce(v_full ->> 'path', v_full ->> 'code', v_full ->> 'sku', v_full ->> 'email', v_full ->> 'name'),
    v_old,
    v_new,
    public.current_actor_id()
  );
  RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp;
