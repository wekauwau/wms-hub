-- Privileges for the runtime roles. Run as wms_owner AFTER every migration (idempotent):
--   psql "$DATABASE_URL_OWNER" -v ON_ERROR_STOP=1 -f packages/api/db/grants.sql
-- Not part of the Atlas schema/migrations on purpose: roles are cluster-level, and the Atlas dev
-- database does not have them. The roles themselves are created by db/roles/<env>/*.sql.
--
-- wms_owner  owns every object, runs migrations, never used by the app at runtime
-- wms_app    the API: DML on public, INSERT + SELECT on ledger, SELECT on audit
-- wms_ro     reporting: SELECT only

REVOKE CREATE ON SCHEMA public FROM public;

GRANT USAGE ON SCHEMA public, ledger, audit TO wms_app, wms_ro;

-- ---------------------------------------------------------------- public: app DML
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO wms_app;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO wms_app; -- doc_no sequences (identity columns need nothing)

-- Derived tables: only the ledger trigger (SECURITY DEFINER, owned by wms_owner) writes them.
-- stock_balances: fully derived
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.stock_balances FROM wms_app;

-- cache columns (status/location/handling unit) of item_serials and handling_units
REVOKE INSERT, UPDATE ON public.item_serials FROM wms_app;
GRANT INSERT (item_id, serial_no, lot_id) ON public.item_serials TO wms_app;
GRANT UPDATE (serial_no, lot_id) ON public.item_serials TO wms_app;

REVOKE INSERT, UPDATE ON public.handling_units FROM wms_app;
GRANT INSERT (warehouse_id, code, type) ON public.handling_units TO wms_app;
GRANT UPDATE (type, status) ON public.handling_units TO wms_app;

-- document quantities (received/picked/shipped) are derived from movements
REVOKE INSERT, UPDATE ON public.receipt_lines FROM wms_app;
GRANT INSERT (receipt_id, line_no, item_id, expected_qty, container_id) ON public.receipt_lines TO wms_app;
GRANT UPDATE (line_no, expected_qty, container_id) ON public.receipt_lines TO wms_app;

REVOKE INSERT, UPDATE ON public.shipment_lines FROM wms_app;
GRANT INSERT (shipment_id, line_no, item_id, qty, container_id) ON public.shipment_lines TO wms_app;
GRANT UPDATE (line_no, qty, container_id) ON public.shipment_lines TO wms_app;

-- reservations are created by reserve_stock() (checks availability); consumption is done by the ledger trigger
REVOKE INSERT, UPDATE ON public.stock_reservations FROM wms_app;
GRANT UPDATE (status) ON public.stock_reservations TO wms_app; -- release

-- ---------------------------------------------------------------- ledger / audit: append-only
GRANT SELECT, INSERT ON ledger.stock_movements TO wms_app;
REVOKE UPDATE, DELETE, TRUNCATE ON ledger.stock_movements FROM wms_app;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA ledger TO wms_app; -- move_group default

-- written by triggers only
GRANT SELECT ON ledger.document_status_events, audit.change_log TO wms_app;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON ledger.document_status_events, audit.change_log FROM wms_app;

-- ---------------------------------------------------------------- reporting
GRANT SELECT ON ALL TABLES IN SCHEMA public, ledger, audit TO wms_ro;

-- ---------------------------------------------------------------- functions
-- Helpers that write balances / take locks must not be callable by the app: that would bypass the ledger.
REVOKE EXECUTE ON FUNCTION ledger.apply_balance(bigint, bigint, bigint, bigint, numeric) FROM public;
REVOKE EXECUTE ON FUNCTION ledger.lock_and_check_location(bigint) FROM public;
REVOKE EXECUTE ON FUNCTION ledger.validate_stock_movement() FROM public;
REVOKE EXECUTE ON FUNCTION ledger.apply_stock_movement() FROM public;
REVOKE EXECUTE ON FUNCTION public.log_document_status() FROM public;
REVOKE EXECUTE ON FUNCTION audit.log_change() FROM public;

-- the API-facing ones
REVOKE EXECUTE ON FUNCTION public.reserve_stock(bigint, numeric, bigint, bigint) FROM public;
GRANT EXECUTE ON FUNCTION public.reserve_stock(bigint, numeric, bigint, bigint) TO wms_app;
GRANT EXECUTE ON FUNCTION public.user_has_permission(bigint, text, bigint) TO wms_app, wms_ro;
