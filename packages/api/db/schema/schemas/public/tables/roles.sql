-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql

-- NOTE: rbac catalog tables (roles, permissions) have no public_id:
-- - it's an admin-facing internal config, the API addresses it by `name`
-- - faster rbac lookup
CREATE TABLE roles (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name text NOT NULL UNIQUE,
  description text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_name_length CHECK (length(name) <= 100)
);

CREATE TRIGGER trg_roles_updated_at
BEFORE UPDATE ON roles
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
