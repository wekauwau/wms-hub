-- atlas:import audit.sql
-- atlas:import functions/log_change.sql
-- atlas:import tables/change_log.sql
-- atlas:import ../public/tables/users.sql
-- atlas:import ../public/tables/roles.sql
-- atlas:import ../public/tables/permissions.sql
-- atlas:import ../public/tables/role_permissions.sql
-- atlas:import ../public/tables/user_roles.sql
-- atlas:import ../public/tables/uoms.sql
-- atlas:import ../public/tables/locations.sql
-- atlas:import ../public/tables/items.sql
-- atlas:import ../public/tables/item_uoms.sql
-- atlas:import ../public/tables/partners.sql
-- atlas:import ../public/tables/partner_roles.sql

-- NOTE: which tables are audited (master data + RBAC). High-volume/derived tables are not:
-- the ledger is its own audit trail, balances/caches are derived, documents have status events.
-- Excluded columns: users.password_hash (secret), locations.path (derived from code + parent_id)

CREATE TRIGGER trg_users_audit
AFTER INSERT OR UPDATE OR DELETE ON public.users
FOR EACH ROW
EXECUTE FUNCTION audit.log_change('password_hash');

CREATE TRIGGER trg_roles_audit
AFTER INSERT OR UPDATE OR DELETE ON public.roles
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();

CREATE TRIGGER trg_permissions_audit
AFTER INSERT OR UPDATE OR DELETE ON public.permissions
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();

CREATE TRIGGER trg_role_permissions_audit
AFTER INSERT OR UPDATE OR DELETE ON public.role_permissions
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();

CREATE TRIGGER trg_user_roles_audit
AFTER INSERT OR UPDATE OR DELETE ON public.user_roles
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();

CREATE TRIGGER trg_uoms_audit
AFTER INSERT OR UPDATE OR DELETE ON public.uoms
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();

CREATE TRIGGER trg_locations_audit
AFTER INSERT OR UPDATE OR DELETE ON public.locations
FOR EACH ROW
EXECUTE FUNCTION audit.log_change('path');

CREATE TRIGGER trg_items_audit
AFTER INSERT OR UPDATE OR DELETE ON public.items
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();

CREATE TRIGGER trg_item_uoms_audit
AFTER INSERT OR UPDATE OR DELETE ON public.item_uoms
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();

CREATE TRIGGER trg_partners_audit
AFTER INSERT OR UPDATE OR DELETE ON public.partners
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();

CREATE TRIGGER trg_partner_roles_audit
AFTER INSERT OR UPDATE OR DELETE ON public.partner_roles
FOR EACH ROW
EXECUTE FUNCTION audit.log_change();
