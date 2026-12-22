env "local" {
  src = "file://db/schema/main.sql"
  # NOTE: the OWNER role (it creates/alters objects), not the app role.
  # Atlas does not read .env: `set -a; . ../../.env; set +a` (or direnv) before running atlas
  url = getenv("DATABASE_URL_OWNER")
  # NOTE: no search_path in the url: multi-schema mode (public, ledger, audit)
  dev = "docker://postgres/19/dev?sslmode=disable"
  migration {
    dir = "file://db/migrations"
  }
}
