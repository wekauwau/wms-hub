#!/usr/bin/env bash
set -euo pipefail

POSTGRES_USER="${POSTGRES_USER:-wms_hub}"
POSTGRES_DB="${POSTGRES_DB:-wms_hub}"

if [[ "${POSTGRES_DB}" == "postgres" ]]; then
  echo "error: refusing to reset maintenance database 'postgres'" >&2
  exit 1
fi

docker compose up -d --wait postgres

docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres <<SQL
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE datname = '${POSTGRES_DB}'
  AND pid <> pg_backend_pid();

DROP DATABASE IF EXISTS "${POSTGRES_DB}";
CREATE DATABASE "${POSTGRES_DB}";
SQL

pnpm db:bootstrap
