-- Dev only (mounted into /docker-entrypoint-initdb.d, runs once on an empty data dir).
-- Roles are cluster-level, so they can't live in the Atlas schema/migrations.
-- Table/sequence/function privileges: packages/api/db/grants.sql (run after migrations).
-- Real environments: create the same roles with real secrets outside of this repo.

CREATE ROLE wms_owner LOGIN PASSWORD 'wms_owner'; -- owns objects, runs migrations
CREATE ROLE wms_app LOGIN PASSWORD 'wms_app';     -- runtime (API)
CREATE ROLE wms_ro LOGIN PASSWORD 'wms_ro';       -- reporting, read-only

-- the database owner may create objects and the (trusted) ltree extension
DO $$
BEGIN
  EXECUTE format('ALTER DATABASE %I OWNER TO wms_owner', current_database());
END
$$;
