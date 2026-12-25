#!/usr/bin/env bash
set -euo pipefail

POSTGRES_USER="${POSTGRES_USER:-wms_hub}"
POSTGRES_DB="${POSTGRES_DB:-wms_hub}"

docker compose up -d --wait postgres

role_exists="$(
  docker compose exec -T postgres psql -tAc \
    "SELECT 1 FROM pg_roles WHERE rolname = 'wms_owner'" \
    -U "$POSTGRES_USER" -d postgres
)"
if [ "$role_exists" != "1" ]; then
  echo "error: role wms_owner missing (check ./db/roles/dev or reset pgdata volume)" >&2
  exit 1
fi

docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres \
  -c "ALTER DATABASE \"${POSTGRES_DB}\" OWNER TO wms_owner;"

docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
  -c "ALTER SCHEMA public OWNER TO wms_owner; GRANT ALL ON SCHEMA public TO wms_owner;"
