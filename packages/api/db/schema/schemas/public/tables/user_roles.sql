-- atlas:import ../public.sql
-- atlas:import users.sql
-- atlas:import roles.sql
-- atlas:import locations.sql
-- atlas:import ../functions/check_is_warehouse.sql

-- warehouse_id: role scope. NULL means global
-- NOTE: surrogate id + public_id: the revoke endpoint addresses one grant without
-- branching on a NULL warehouse
CREATE TABLE user_roles (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  user_id bigint NOT NULL REFERENCES users ON DELETE CASCADE,
  -- NOTE: RESTRICT: deleting a role that is still granted must fail, not silently strip permissions
  role_id bigint NOT NULL REFERENCES roles ON DELETE RESTRICT,
  warehouse_id bigint REFERENCES locations ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),

  -- NOTE: one constraint for both scoped and global grants (a global grant is a NULL warehouse)
  CONSTRAINT ux_user_roles_scope UNIQUE NULLS NOT DISTINCT (user_id, role_id, warehouse_id)
);

CREATE INDEX ix_user_roles_role ON user_roles (role_id);

CREATE INDEX ix_user_roles_warehouse ON user_roles (warehouse_id) WHERE warehouse_id IS NOT NULL;

CREATE TRIGGER trg_user_roles_check_warehouse
BEFORE INSERT OR UPDATE OF warehouse_id ON user_roles
FOR EACH ROW
EXECUTE FUNCTION check_is_warehouse('warehouse_id');
