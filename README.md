# Setup & Usage

1. Copy `.env.example` to `.env` and adjust local credentials if needed.
2. Start PostgreSQL:

```sh
docker compose up -d
```

3. Run linters and formatting checks:

```sh
pnpm check
pnpm sqlfluff
```

# DB Workflow

- Local dev roles are bootstrapped on a fresh volume from `db/roles/dev/` via Docker `entrypoint-initdb.d`.
- Migrations are planned for `dbmate` (currently held while schema design is finalized), paired with `squawk` for DDL checks and `kysely-codegen` for TypeScript DB types.
- Re-run `packages/api/db/grants.sql` as `wms_owner` after schema/migration applies once migrations are active.
