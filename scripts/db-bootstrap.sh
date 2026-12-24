#!/usr/bin/env bash
set -euo pipefail

POSTGRES_USER="${POSTGRES_USER:-wms_hub}"
POSTGRES_DB="${POSTGRES_DB:-wms_hub}"

docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres <<SQL
ALTER DATABASE "${POSTGRES_DB}" OWNER TO wms_owner;
SQL

docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" <<SQL
ALTER SCHEMA public OWNER TO wms_owner;
GRANT ALL ON SCHEMA public TO wms_owner;
SQL
