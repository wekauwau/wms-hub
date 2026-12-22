-- Local development bootstrap roles (mounted at /docker-entrypoint-initdb.d on first init).
-- Safe to re-run via psql against an existing cluster after editing passwords/attributes.

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'wms_owner') THEN
    CREATE ROLE wms_owner LOGIN CREATEDB NOSUPERUSER NOCREATEROLE NOREPLICATION PASSWORD 'wms_owner_dev';
  ELSE
    ALTER ROLE wms_owner WITH LOGIN CREATEDB NOSUPERUSER NOCREATEROLE NOREPLICATION PASSWORD 'wms_owner_dev';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'wms_app') THEN
    CREATE ROLE wms_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD 'wms_app_dev';
  ELSE
    ALTER ROLE wms_app WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD 'wms_app_dev';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'wms_ro') THEN
    CREATE ROLE wms_ro LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD 'wms_ro_dev';
  ELSE
    ALTER ROLE wms_ro WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD 'wms_ro_dev';
  END IF;
END
$$;
