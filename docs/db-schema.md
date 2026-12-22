# WMS-Hub Database Schema Design

Single-tenant PostgreSQL 19 database managed with **dbmate** (`db/migrations`) and queried via **Kysely**.

## Architecture & Schemas

| Schema | Purpose | Mutability |
| :--- | :--- | :--- |
| `public` | Identity/RBAC, locations, master data, inbound/outbound docs, reservations, balances, views | Mutable CRUD (balances trigger-only) |
| `ledger` | Immutable stock movement ledger and document status history | Append-only (`INSERT` + `SELECT` for app) |
| `audit` | Change snapshots for compliance and debugging | Append-only (`INSERT` + `SELECT` for app) |

## Key Tables by Schema

### `public`
- **Identity & RBAC:** `users`, `roles`, `permissions`, `role_permissions`, `user_roles` (warehouse-scoped via nullable `warehouse_id`; `user_has_permission` replaces role-only checks).
- **Locations:** `locations` (`ltree` hierarchy with monotonic rank validation; `is_active` for deactivation; hard-delete restricted when referenced by movements).
- **Master data:** `uoms`, `items`, `item_uoms`, `lots`, `item_serials` (cached `location_id` & `handling_unit_id`), `partners`, `partner_roles`, `handling_units` (flat `pallet | rack` in v1).
- **Inbound / Outbound:** `receipts`, `receipt_lines`, `receipt_local`, `receipt_international`, `receipt_containers`, plus matching `shipment_*` tables.
- **Stock state:** `stock_balances` (surrogate `id` + `UNIQUE NULLS NOT DISTINCT` natural key; trigger-maintained) and `stock_reservations` (soft warehouse reservations in v1, with optional `serial_id` hard-hold for serial-tracked items).
- **Views:** `v_locations_effective`, `v_stock_overview`, `v_incoming`.

### `ledger`
- `stock_movements`: Append-only movements with `idempotency_key`, `move_group_id`, `reversal_of_id`, `ON DELETE RESTRICT` on `locations`, and document-line links.
- `document_status_events`: Append-only status transition log for receipts and shipments.

### `audit`
- `change_log`: Stores `row_id`, `row_public_id`, business-key snapshot, action, and `old`/`new` JSONB payloads.

## Functions & Triggers

- **Path & hierarchy:** `set_location_path`, `propagate_location_path`, monotonic `location_type` rank check, and `check_user_roles_warehouse_type`.
- **Timestamps:** `set_updated_at` on mutable tables.
- **Ledger guards & applier:**
  - `BEFORE INSERT` validation (effective-active locations, lot/serial rules, override permission check).
  - `AFTER INSERT` applier (`SECURITY DEFINER`, owned by `wms_owner`, pinned `search_path`) updating `stock_balances` and serial/HU location caches.
- **Immutability & audit:** Append-only guard triggers on `ledger` and `audit`; generic audit trigger on audited `public` tables.

## ID Strategy

- **Dual IDs on API-addressed entities (`E`):** `bigint GENERATED ALWAYS AS IDENTITY` internal `id` + `uuid NOT NULL UNIQUE DEFAULT uuidv7()` `public_id`.
- **Non-entity categories:** Lookups (`L`) and child lines (`C`) use internal IDs; 1:1 tables (`1:1`) share parent PK; junctions (`J`) use composite PKs; append-only facts (`F`) use identity `id`; balances (`S`) use surrogate `id` + `UNIQUE NULLS NOT DISTINCT`.
- **Barcodes & APIs:** Barcodes encode business keys (`sku`, `code`, SSCC); URLs use `public_id`; FKs stay `bigint`.

## Database Roles

| Role | Privileges | Usage |
| :--- | :--- | :--- |
| `wms_owner` | Owns schemas, tables, views, and `SECURITY DEFINER` functions | Runs `dbmate` migrations and schema dumps |
| `wms_app` | `public` DML (excluding direct writes to `stock_balances`); `INSERT, SELECT` on `ledger` and `audit` | Fastify API runtime (`DATABASE_URL`) |
| `wms_ro` | `SELECT` across schemas | Reporting / read-only inspection |

