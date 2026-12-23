-- atlas:import ../audit.sql
-- atlas:import ../../public/functions/forbid_modification.sql
-- atlas:import ../../public/tables/users.sql

-- NOTE: APPEND-ONLY. Master-data/RBAC changes, written by audit.log_change().
-- No FK to the audited rows: they can be hard-deleted, `row_key` keeps a readable snapshot.
-- actor_id is NULL for changes made outside the app (migrations, psql).
CREATE TABLE audit.change_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name text NOT NULL, -- schema-qualified: public.locations
  action text NOT NULL,
  row_id bigint, -- NULL for tables without id (junctions)
  row_public_id uuid,
  row_key text, -- business key snapshot, see audit.log_change()
  old_data jsonb, -- NULL on insert
  new_data jsonb, -- NULL on delete. Update: changed columns only
  actor_id bigint REFERENCES public.users ON DELETE RESTRICT,
  occurred_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_action CHECK (action IN ('insert', 'update', 'delete'))
);

CREATE INDEX ix_change_log_row ON audit.change_log (table_name, row_id);

CREATE INDEX ix_change_log_row_public_id ON audit.change_log (row_public_id) WHERE row_public_id IS NOT NULL;

CREATE INDEX ix_change_log_actor ON audit.change_log (actor_id) WHERE actor_id IS NOT NULL;

CREATE INDEX ix_change_log_occurred_at ON audit.change_log USING brin (occurred_at);

CREATE TRIGGER trg_change_log_append_only
BEFORE UPDATE OR DELETE ON audit.change_log
FOR EACH ROW
EXECUTE FUNCTION public.forbid_modification();

CREATE TRIGGER trg_change_log_no_truncate
BEFORE TRUNCATE ON audit.change_log
FOR EACH STATEMENT
EXECUTE FUNCTION public.forbid_modification();
