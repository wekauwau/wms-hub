-- atlas:import ../public.sql
-- atlas:import ../tables/users.sql
-- atlas:import ../tables/permissions.sql
-- atlas:import ../tables/role_permissions.sql
-- atlas:import ../tables/user_roles.sql

-- NOTE: permission check regardless of which role grants it.
-- p_warehouse_id NULL: only global grants count. Soft-deleted users have no permissions.
CREATE OR REPLACE FUNCTION user_has_permission(
  p_user_id bigint, p_permission text, p_warehouse_id bigint DEFAULT NULL
) RETURNS boolean AS $$
  SELECT EXISTS (
    SELECT 1
    FROM users u
    JOIN user_roles ur ON ur.user_id = u.id
    JOIN role_permissions rp ON rp.role_id = ur.role_id
    JOIN permissions p ON p.id = rp.permission_id
    WHERE u.id = p_user_id AND u.deleted_at IS NULL
      AND p.name = p_permission
      AND (ur.warehouse_id IS NULL OR ur.warehouse_id = p_warehouse_id)
  );
$$ LANGUAGE sql STABLE;
