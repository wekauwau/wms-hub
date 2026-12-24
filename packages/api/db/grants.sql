-- Baseline grants for wms_owner, wms_app, and wms_ro.
-- Safe to re-run as wms_owner after migrations; re-verify after Step 10
-- once stock_balances, views, and SECURITY DEFINER functions exist.

-- Schema access
GRANT USAGE, CREATE ON SCHEMA public TO wms_owner;
GRANT USAGE, CREATE ON SCHEMA ledger TO wms_owner;
GRANT USAGE, CREATE ON SCHEMA audit TO wms_owner;

GRANT USAGE ON SCHEMA public TO wms_app;
GRANT USAGE ON SCHEMA ledger TO wms_app;
GRANT USAGE ON SCHEMA audit TO wms_app;

GRANT USAGE ON SCHEMA public TO wms_ro;
GRANT USAGE ON SCHEMA ledger TO wms_ro;
GRANT USAGE ON SCHEMA audit TO wms_ro;

-- Default privileges for future objects created by wms_owner
ALTER DEFAULT PRIVILEGES FOR ROLE wms_owner IN SCHEMA public
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO wms_app;
ALTER DEFAULT PRIVILEGES FOR ROLE wms_owner IN SCHEMA public
GRANT USAGE, SELECT ON SEQUENCES TO wms_app;

ALTER DEFAULT PRIVILEGES FOR ROLE wms_owner IN SCHEMA public
GRANT SELECT ON TABLES TO wms_ro;

ALTER DEFAULT PRIVILEGES FOR ROLE wms_owner IN SCHEMA ledger
GRANT SELECT, INSERT ON TABLES TO wms_app;
ALTER DEFAULT PRIVILEGES FOR ROLE wms_owner IN SCHEMA ledger
GRANT USAGE, SELECT ON SEQUENCES TO wms_app;
ALTER DEFAULT PRIVILEGES FOR ROLE wms_owner IN SCHEMA ledger
GRANT SELECT ON TABLES TO wms_ro;

ALTER DEFAULT PRIVILEGES FOR ROLE wms_owner IN SCHEMA audit
GRANT SELECT ON TABLES TO wms_app, wms_ro;
