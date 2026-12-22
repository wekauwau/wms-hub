-- atlas:import ../public.sql
-- atlas:import roles.sql
-- atlas:import permissions.sql

-- NOTE: no updated_at. No UPDATE
CREATE TABLE role_permissions (
  role_id bigint NOT NULL REFERENCES roles ON DELETE CASCADE,
  permission_id bigint NOT NULL REFERENCES permissions ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),

  PRIMARY KEY (role_id, permission_id)
);

-- NOTE: FK index, the PK only covers lookups by role
CREATE INDEX ix_role_permissions_permission ON role_permissions (permission_id);
