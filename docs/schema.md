# WMS Hub: database design

PostgreSQL 19 (needs 18+ for `uuidv7()`), single-tenant (one company per deployment), self-managed warehouses (the company owns the goods, no stock-owner dimension). Migrations are managed with `dbmate` (`packages/api/db/migrations`, dumping `packages/api/db/schema.sql`), paired with `squawk` for DDL checks and `kysely-codegen` for TypeScript DB types; cluster roles live in `db/roles/dev/01_roles.sql` and role grants live in `packages/api/db/grants.sql`.

- [1. Overview](#1-overview)
- [2. Conventions](#2-conventions)
- [3. Domains and tables](#3-domains-and-tables)
- [4. The stock model](#4-the-stock-model)
- [5. Integrity map](#5-integrity-map-where-each-rule-is-enforced)
- [6. Functions and triggers](#6-functions-and-triggers)
- [7. Security model](#7-security-model)
- [8. Application contract](#8-application-contract)
- [9. Operations](#9-operations)
- [10. Deferred](#10-deferred)
- [Appendix A: column reference](#appendix-a-column-reference-generated)
- [Appendix B: changes vs the earlier WIP schema](#appendix-b-changes-vs-the-earlier-wip-schema)

## 1. Overview

Three PostgreSQL schemas, separated so permissions can be enforced per schema:

| Schema | Content | App role (`wms_app`) |
|---|---|---|
| `public` | mutable app data: RBAC, locations, master data, documents, current stock | read/write (with exceptions, see [7](#7-security-model)) |
| `ledger` | append-only facts: `stock_movements`, `document_status_events` | `INSERT` + `SELECT` on movements, `SELECT` on events |
| `audit` | append-only change log of master data/RBAC | `SELECT` only (rows are written by trigger) |

Numbers: 29 tables, 3 views, 19 functions, 53 triggers.

```text
public
  Identity & access   users, roles, permissions, role_permissions, user_roles
  Locations           uoms, locations
  Master data         items, item_uoms, lots, item_serials, partners, partner_roles
  Handling units      handling_units
  Inbound             receipts, receipt_lines, receipt_containers, receipt_local, receipt_international
  Outbound            shipments, shipment_lines, shipment_containers, shipment_local, shipment_international
  Stock state         stock_balances (derived cache), stock_reservations
  Views               v_locations_effective, v_incoming, v_stock_overview
ledger                stock_movements, document_status_events
audit                 change_log

```

Core idea: **`ledger.stock_movements` is the source of truth for stock.** Everything else about stock (`stock_balances`, serial and pallet locations, received/picked/shipped quantities, reservation consumption) is derived from it by one trigger, in the same transaction, and the app role cannot write those tables directly.

```mermaid
erDiagram
  users ||--o{ user_roles : has
  roles ||--o{ user_roles : granted
  roles ||--o{ role_permissions : has
  permissions ||--o{ role_permissions : in
  locations ||--o{ user_roles : "scopes (warehouse)"
  locations ||--o{ locations : "parent"
  uoms ||--o{ items : "base uom"
  uoms ||--o{ locations : "capacity unit"
  items ||--o{ item_uoms : converts
  items ||--o{ lots : has
  items ||--o{ item_serials : has
  partners ||--o{ partner_roles : has
  partner_roles ||--o{ receipts : supplier
  partner_roles ||--o{ shipments : customer
  receipts ||--o{ receipt_lines : has
  receipts ||--o{ receipt_containers : has
  receipts ||--o| receipt_local : "detail (local)"
  receipts ||--o| receipt_international : "detail (international)"
  shipments ||--o{ shipment_lines : has
  shipments ||--o{ shipment_containers : has
  shipments ||--o| shipment_local : "detail (local)"
  shipments ||--o| shipment_international : "detail (international)"
  shipment_lines ||--o{ stock_reservations : reserves
  items ||--o{ stock_balances : ""
  locations ||--o{ stock_balances : ""
  handling_units ||--o{ stock_balances : ""
  items ||--o{ stock_movements : ""
  locations ||--o{ stock_movements : "from / to"
  handling_units ||--o{ stock_movements : "from / to"
  receipt_lines ||--o{ stock_movements : "receive"
  shipment_lines ||--o{ stock_movements : "pick / ship"
  stock_movements ||--o| stock_movements : "reversal_of"
  receipts ||--o{ document_status_events : ""
  shipments ||--o{ document_status_events : ""

```

## 2. Conventions

### 2.1 IDs

Dual ID everywhere an entity is addressed from outside:

```sql
id        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- internal: FKs, joins. Never leaves the API
public_id uuid   NOT NULL UNIQUE DEFAULT uuidv7()            -- external: URLs, API payloads

```

* `bigint` internally: half the index size of uuid on FK-heavy tables (balances, ledger).
* `uuidv7` (time-ordered, PG18+): the unique index on `public_id` is append-mostly, so no random-insert page splits. Trade-off: it leaks creation time (ms), harmless here because `created_at` is exposed anyway. Reconsider if third parties ever receive document ids.
* A table gets a `public_id` only if an API route addresses a single row of it by itself.

| Category | Rule | Tables |
| --- | --- | --- |
| Entity | `id` + `public_id` + business key | `users`, `user_roles`, `locations`, `items`, `lots`, `item_serials`, `handling_units`, `partners`, `receipts`, `shipments` |
| Lookup (admin-managed) | `id` only, unique `code`/`name`, API addresses it by that | `roles`, `permissions`, `uoms` |
| Child/line | `id` only, `line_no` unique per parent, addressed through the parent | `receipt_lines`, `shipment_lines`, `*_containers`, `stock_reservations` |
| 1:1 detail | PK = FK to the parent | `receipt_local`, `receipt_international`, `shipment_local`, `shipment_international` |
| Junction | composite PK, no `id` | `role_permissions`, `partner_roles`, `item_uoms` |
| Fact (append-only) | `id` only | `stock_movements`, `document_status_events`, `change_log` |
| State/cache | surrogate `id` + `UNIQUE NULLS NOT DISTINCT` on the natural key (a PK can't contain NULLs) | `stock_balances` |

Human-readable business keys are separate from ids: `sku`, partner `code`, location `code`/`path`, handling unit `code` (SSCC), `lot_no`, `serial_no`, document `doc_no` (`RCV-000123`, `SHP-000123`, per-type sequence, gaps allowed). **Barcodes encode business keys, never `id`/`public_id`.**

### 2.2 Quantities and units

* Every quantity (documents, ledger, balances, capacity of a bin in `uoms`) is `decimal(18,4)` in the **item's base UoM**. `item_uoms` only converts user input/display (`1 uom = factor base units`, same dimension only).
* `uoms` is one table for item units and location capacity units, with a `dimension` (`count`, `mass`, `volume`, `length`, `area`).
* `items.tracking` (`none | lot | serial`) and `items.base_uom_id` are frozen once the item appears in a movement or a document line.

### 2.3 Deleting

| Kind | Policy |
| --- | --- |
| Users | soft delete (`deleted_at`) |
| Locations | hard delete allowed only while unused. A subtree is removed in one statement (`DELETE ... WHERE path <@ 'KRW'`). A location with movement history can only be deactivated (`is_active = false`) |
| Documents | never deleted once created (creation logs a status event, FK is RESTRICT): cancel instead |
| Ledger/audit | never |
| FKs | `RESTRICT` everywhere where history matters, `CASCADE` for pure children (lines, containers, junctions). Self FKs of `locations` stay `NO ACTION` so the one-statement subtree delete works |

### 2.4 Naming

`ck_*` CHECK, `ux_*` unique, `ix_*` index, `fk_*` named (composite) FK, `trg_<table>_*` triggers, `seq_*` sequences, enums `<concept>` in snake_case. Constraint names are part of the API contract: see [8.4](https://www.google.com/search?q=%2384-error-mapping).

## 3. Domains and tables

### 3.1 Identity & access

| Table | Purpose |
| --- | --- |
| `users` | accounts, soft-deleted. `email` lowercase, unique among active users |
| `roles`, `permissions` | admin-managed catalogs, no `public_id` |
| `role_permissions` | PK `(role_id, permission_id)`, extra index on `permission_id` |
| `user_roles` | grant of a role to a user, scoped to a warehouse (`warehouse_id`) or global (`NULL`). One constraint `UNIQUE NULLS NOT DISTINCT (user_id, role_id, warehouse_id)` covers both. Surrogate id + `public_id` so a revoke endpoint addresses one grant. `role_id` is `RESTRICT`: a role in use can't be deleted |

Authorization is permission based: `user_has_permission(user_id, 'movement.override', warehouse_id)`. A `NULL` warehouse only matches global grants; a scoped grant matches its own warehouse; soft-deleted users have no permissions.

### 3.2 Locations

`locations` is one ltree-based tree for all five types: `warehouse > zone > aisle > shelf > bin`.

| Column | Notes |
| --- | --- |
| `code` | `[A-Z0-9_]+`, source of truth (no `-`, no `.`) |
| `path` (ltree) | **derived** from parent path + `code`. `UNIQUE (path)` is what enforces sibling-unique codes and gives a btree for barcode lookups |
| `warehouse_id` | **derived**, self for warehouses (synced via `sync_root_warehouse_id` `AFTER INSERT`) |
| `type` | immutable |
| `purpose` | `storage |
| `is_active` | own flag. *Effective* active = itself and all ancestors (view) |
| `capacity`, `uom_id` | both or neither, positive |
| `address`, `description` | warehouses only |

Hierarchy rules (trigger `set_location_path`, error constraint `ck_location_hierarchy`):

* a child's type must come after its parent's in the enum order (`warehouse < zone < aisle < shelf < bin`), which also makes cycles impossible;
* only zones may sit directly under a warehouse, so every aisle/shelf/bin has a zone ancestor;
* levels may be skipped: a `bin` can sit directly under a `zone` (docks, staging lanes, floor bays for big items like car bodies).

Renaming a location or moving a subtree rewrites `path` (and `warehouse_id`) of all descendants in one statement (`propagate_location_path`). **Printed barcodes encode the path, so a rename means reprinting labels.**

Stock lives in **bins only**. A "bin" is any storage position of any size (rack slot, floor bay, dock lane).

### 3.3 Master data

| Table | Purpose |
| --- | --- |
| `uoms` | units (`PCS`, `BOX`, `KG`, `PLT`...) with a dimension |
| `items` | `sku`, `base_uom_id`, `tracking`, weight/dimensions, `is_active` |
| `item_uoms` | conversion `(item, uom) -> factor`, dimension-checked against the base UoM |
| `lots` | `(item, lot_no)`, optional manufacture/expiry dates. Only for lot-tracked items (composite FK) |
| `item_serials` | one row per physical unit of a serial-tracked item. `status`, `location_id`, `handling_unit_id` are **caches written by the ledger trigger only** |
| `partners` | every external party (code, name, tax id, contact) |
| `partner_roles` | `(partner_id, role)` with `supplier |

Serial status: `registered` (known, not received) → `in_stock` → `shipped | returned | scrapped`. A reversal of a receive returns it to `registered`.

### 3.4 Handling units (pallets, racks)

`handling_units`: `code` (printed label, e.g. SSCC, keep immutable), `type` (`pallet | rack`), `status` (`active | retired`), `warehouse_id`, `location_id` (cache: where its stock is, `NULL` when empty/outside). **Flat** in v1 (no nesting).

Contents are not stored on the pallet: they are the `stock_balances` rows with that `handling_unit_id`. All stock of a pallet is in exactly one location (checked at commit).

### 3.5 Inbound and outbound documents

Same shape for both directions:

```text
receipts  / shipments                header: doc_no, warehouse, partner (supplier / customer), flow, status, dates
  *_lines                            item, qty (base UoM), line_no, optional container; derived quantities
  *_containers                       container_no (ISO 6346 check digit), seal, type, free-time deadline
  *_local          (1:1)             truck plate, driver, delivery note no. (surat jalan), carrier
  *_international  (1:1)             BL no., vessel/voyage, ports, ETD/ETA, customs doc (PIB/PEB), carrier

```

* `flow` is `local | international`. The detail table of the other flow can't be attached (composite FK `(id, flow)`), and `flow` can't be changed once a detail exists.
* The partner must really have the right role (composite FK to `partner_roles`: a supplier on receipts, a customer on shipments, a carrier on the detail tables).
* Containers are **per-document rows, not a global master**: the same physical box number returns on many trips and belongs to the shipping line. A line's container must belong to the same document.
* Derived quantities, maintained by the ledger trigger (the app role can't write them): `receipt_lines.received_qty`, `shipment_lines.picked_qty`, `shipment_lines.shipped_qty` (`shipped <= picked <= qty`).
* Status transitions are logged by trigger into `ledger.document_status_events` (who/when/from/to). A receipt is an expected-receipt (ASN) record; the ERP/PO number is the text column `external_ref`.
* Statuses: receipts `expected, in_transit, arrived, receiving, completed, cancelled`; shipments `draft, confirmed, picking, staged, shipped, cancelled`. The DB does not enforce the transition graph (app responsibility).

### 3.6 Stock state

* `stock_balances`: derived cache, key `(item_id, location_id, lot_id, handling_unit_id)` with `NULLS NOT DISTINCT`, `CHECK (qty >= 0)`. Rows stay at 0.
* `stock_reservations`: soft, warehouse-level promises for a shipment line (see [4.4](https://www.google.com/search?q=%2344-reservations)).

### 3.7 Ledger and audit

* `ledger.stock_movements`: see [4](https://www.google.com/search?q=%234-the-stock-model).
* `ledger.document_status_events`: exactly one of `receipt_id`/`shipment_id`.
* `audit.change_log`: `table_name`, `action`, `row_id`, `row_public_id`, `row_key` (business-key snapshot, since locations are hard-deleted), `old_data`/`new_data` (jsonb), `actor_id`, `occurred_at`. UPDATE rows only contain the changed columns, an UPDATE that changed nothing but `updated_at` is not logged. Excluded columns: `users.password_hash`, `locations.path`. Audited tables: users, roles, permissions, role_permissions, user_roles, uoms, locations, items, item_uoms, partners, partner_roles.

## 4. The stock model

### 4.1 Movements

`ledger.stock_movements`: append-only, `qty > 0` in base UoM, direction comes from `from`/`to`:

| `movement_type` | from | to | Notes |
| --- | --- | --- | --- |
| `receive` | outside (`NULL`) | bin | may reference a `receipt_line_id` |
| `putaway`, `transfer` | bin | bin | also pack/unpack: same bin, different handling unit |
| `pick` | bin | bin | references a `shipment_line_id`, consumes reservations |
| `ship` | bin | outside | references a `shipment_line_id` |
| `adjust_in` | outside | bin | count correction |
| `adjust_out`, `scrap`, `return_to_supplier` | bin | outside |  |
| `reversal` | inverse of an earlier row |  | `reversal_of_id`, the only way to correct a mistake |

Other columns: `item_id`, `lot_id`, `serial_id`, `from/to_handling_unit_id`, `reason_code` (`qc_pending, qc_failed, damaged, expired, customs_hold, released, count_correction, other`), `move_group_id` (rows of one physical action, e.g. a pallet move = one row per item/lot on it), `idempotency_key`, `actor_id`, `occurred_at` (business time), `created_at`.

What happens on `INSERT` (all in the caller's transaction):

1. `BEFORE` trigger `validate_stock_movement`: actor, tracking rules, serial/pallet consistency, bins only, same warehouse, effectively active locations, document references, reversal shape.
2. `AFTER` trigger `apply_stock_movement` (`SECURITY DEFINER`): updates balances (both sides in one deterministic key order), serial and pallet caches, document quantities, reservation consumption. A balance going below zero aborts the whole transaction, ledger row included (`ck_qty_non_negative`).
3. Deferred constraint trigger: at `COMMIT`, every pallet touched has all its stock in one location.

Rules worth knowing:

* **Tracking:** `none` items: no lot/serial. `lot` items: `lot_id` required. `serial` items: `serial_id` required, `qty = 1`, and the serial must really be at the stated source (`status = in_stock`, same bin and pallet). Receiving a unit that is already in stock is rejected.
* **Inactive locations:** moving *into* an effectively inactive location is always rejected. Moving *out* of one (evacuation, e.g. a collapsed rack) requires the `movement.override` permission in that warehouse (SQLSTATE `42501`).
* **Warehouses:** both ends must be in the same warehouse (inter-warehouse transfers are deferred).
* **Reversals:** must be the exact inverse (item, lot, serial, qty, locations, pallets swapped), once per movement, never a reversal of a reversal. They copy the document reference of the original, so `received_qty`/`picked_qty`/`shipped_qty` are corrected. A reversed *pick* does not re-open the consumed reservation (reserve again).
* **Over-receipt** is allowed (`received_qty` may exceed `expected_qty`); **over-picking** is not (`ck_picked_qty`).
* **Pallets:** moving a whole pallet = one row per item/lot with `from_handling_unit_id = to_handling_unit_id`, in one transaction. Moving only part of it while leaving the rest behind fails at commit. A pallet whose last stock leaves has no location.

### 4.2 Balances

`stock_balances` is a rebuildable cache. Reconciliation (must return 0):

```sql
WITH l AS (
  SELECT item_id, location_id, lot_id, handling_unit_id, sum(d) AS q FROM (
    SELECT item_id, to_location_id AS location_id, lot_id, to_handling_unit_id AS handling_unit_id, qty AS d
    FROM ledger.stock_movements WHERE to_location_id IS NOT NULL
    UNION ALL
    SELECT item_id, from_location_id, lot_id, from_handling_unit_id, -qty
    FROM ledger.stock_movements WHERE from_location_id IS NOT NULL) x
  GROUP BY 1, 2, 3, 4)
SELECT count(*) AS mismatches
FROM stock_balances b
FULL JOIN l ON l.item_id = b.item_id AND l.location_id = b.location_id
  AND l.lot_id IS NOT DISTINCT FROM b.lot_id AND l.handling_unit_id IS NOT DISTINCT FROM b.handling_unit_id
WHERE coalesce(b.qty, 0) <> coalesce(l.q, 0);

```

### 4.3 Stock types (`v_stock_overview`, per warehouse and item)

| Column | Meaning |
| --- | --- |
| `on_hand` | everything physically in bins |
| `unavailable` | on-hand outside effectively active `storage` locations: receiving docks, shipping staging, quarantine, inactive locations |
| `reserved` | open reservations not yet picked |
| `available` | on-hand in effectively active `storage` locations minus `reserved` (negative = oversubscribed) |
| `incoming` | open receipt lines (`v_incoming`): not stock yet, derived from documents |
| `atp` | `available + incoming` |

Lifecycle of outbound stock: storage (available) → reserved → picked into a `shipping` bin (on-hand, no longer available) → shipped (leaves).

Quarantine is a **location-based** hold: a zone with `purpose = quarantine`. Entering/leaving it is a normal movement with a `reason_code`. A status-based hold (stock that must stay in place) is deferred. Goods stuck in customs at the port are not in your warehouse: that is an *incoming* receipt status, not quarantine.

### 4.4 Reservations

Soft (warehouse-level) promises: "N of item X are promised to this shipment line". No location: the pick decides where it comes from.

* Create **only** with `reserve_stock(shipment_line_id, qty, lot_id := NULL, serial_id := NULL)`. It takes an advisory lock per `(warehouse, item)`, checks `qty <= available` (and the lot's availability for lot-specific requests) and raises (`P0001`) otherwise. Direct `INSERT` is not granted to the app role.
* `lot_id NULL` = any lot. Serial-tracked items reserve a specific unit (`serial_id`, `qty = 1`), once (partial unique index), only while `in_stock`, matching the shipment's warehouse, item, and optional lot.
* A `pick` movement against the line consumes its open reservations, most specific first (`fulfilled_qty`, status `fulfilled`).
* Status `short` is meant for "no longer covered by available stock" (e.g. after stock moved to quarantine). It is set by the app or a job; the DB does not flip it. Availability simply goes down.
* Releasing a reservation: update `status` to `released` (the app role may update that column only).

## 5. Integrity map: where each rule is enforced

| Rule | Enforced by |
| --- | --- |
| Location code charset, upper case | trigger (early, clean error) + `ck_code_format` |
| Hierarchy order, only zones under warehouse, type immutable | `set_location_path` (`ck_location_hierarchy`) |
| Root warehouse `warehouse_id` self-reference | `sync_root_warehouse_id` (`trg_locations_sync_root_warehouse`) |
| Root ⇔ warehouse, zone ⇔ purpose, capacity needs unit | `ck_root_is_warehouse`, `ck_purpose_zone_only`, `ck_capacity_with_uom` |
| Sibling codes unique, `path = lookup` | `ux_locations_path` |
| Subtree path stays consistent | `propagate_location_path` (one statement, no recursion) |
| `warehouse_id` columns point at warehouses | `check_is_warehouse` trigger (user_roles, handling_units, receipts, shipments) |
| Lot only for lot items, serial only for serial items | composite FKs `fk_lots_item`, `fk_item_serials_item` |
| Lot/serial belongs to the same item (serials, movements, reservations) | composite FKs `(lot_id, item_id)`, `(serial_id, item_id)` |
| `tracking`/`base_uom_id` frozen once used | `forbid_item_semantics_change` |
| Item UoM conversions keep the dimension | `check_item_uom_dimension` |
| Partner has the required role | composite FK to `partner_roles` |
| Detail table matches the document's flow | composite FK `(id, flow)` |
| Container belongs to the same document | composite FK `(container_id, document_id)` |
| Valid container number | `ck_container_no` (`is_valid_container_no`, ISO 6346) |
| No negative stock | `ck_qty_non_negative` via `apply_balance` |
| Bins only, same warehouse, effectively active, evacuation permission | `validate_stock_movement` |
| Serial really at the stated source, tracking rules | `validate_stock_movement` |
| Pallet stock in one location | deferred constraint trigger |
| Direction per movement type, `qty > 0`, no-op, one document ref | `ck_direction`, `ck_qty_positive`, `ck_not_a_noop`, `ck_single_document_ref` |
| Reversal exact inverse, once | `validate_stock_movement`, `ux_stock_movements_reversal_of`, `ck_reversal` |
| No double posting on retry | `ux_stock_movements_idempotency_key` |
| Ledger/audit immutable | no UPDATE/DELETE/TRUNCATE grants + `forbid_modification` trigger + owner/app role separation |
| Balances, serial/pallet caches, document quantities written by the ledger only | column-level grants + `SECURITY DEFINER` trigger |
| Reservation never exceeds availability; serial matches warehouse/item/lot | `reserve_stock()` (advisory lock), no direct INSERT; serial once: `ux_stock_reservations_serial_open` |
| Soft-deleted users cannot act | `user_has_permission`, `validate_stock_movement` actor check |

## 6. Functions and triggers

| Function | Where | Purpose |
| --- | --- | --- |
| `set_updated_at` | `BEFORE UPDATE` on every table with `updated_at` | timestamp |
| `set_location_path` | `locations` BEFORE INSERT/UPDATE OF parent_id, code, type | path/warehouse derivation, hierarchy guard |
| `sync_root_warehouse_id` | `locations` AFTER INSERT, `WHEN parent_id IS NULL AND pg_trigger_depth() = 0` | backfill root warehouse `warehouse_id = id` |
| `propagate_location_path` | `locations` AFTER UPDATE, `WHEN path changed AND pg_trigger_depth() = 0` | subtree rewrite. **Not** `UPDATE OF path`: column-specific triggers ignore columns changed by BEFORE triggers |
| `check_is_warehouse(col)` | several | "this FK must be a warehouse" |
| `check_item_uom_dimension` | `item_uoms` | same dimension as the base UoM |
| `forbid_item_semantics_change` | `items` | freeze tracking/base UoM once used |
| `is_valid_container_no` | `ck_container_no` | ISO 6346 |
| `current_actor_id()` | helper | reads `app.user_id` |
| `user_has_permission` | app/triggers | permission check |
| `log_document_status` | `receipts`/`shipments` AFTER INSERT/UPDATE OF status | status events (`SECURITY DEFINER`) |
| `reserve_stock` | called by the API | guarded reservation (`SECURITY DEFINER`, verifies serial item/lot/warehouse) |
| `forbid_modification` | ledger/audit tables | append-only guard |
| `ledger.validate_stock_movement` | `stock_movements` BEFORE INSERT | validation (`SECURITY DEFINER`) |
| `ledger.apply_stock_movement` | `stock_movements` AFTER INSERT | derived state (`SECURITY DEFINER`) |
| `ledger.check_handling_unit_single_location` | `stock_movements`, deferred constraint trigger | pallet in one location at commit |
| `ledger.apply_balance`, `ledger.lock_and_check_location` | helpers | not callable by the app role |
| `audit.log_change(excluded cols...)` | audited tables | change log (`SECURITY DEFINER`) |

All `SECURITY DEFINER` functions pin `search_path = pg_catalog, public, pg_temp` and are owned by `wms_owner`.

## 7. Security model

Roles (cluster-level, created outside `dbmate` by `db/roles/dev/01_roles.sql` in local dev):

| Role | Use |
| --- | --- |
| `wms_owner` | owns every object, runs `dbmate` migrations and `grants.sql`, never used by the app at runtime. Being a different role from `wms_app` is what stops the app from disabling triggers |
| `wms_app` | the API (`DATABASE_URL`) |
| `wms_ro` | reporting, `SELECT` only |

What `wms_app` can **not** do (see `packages/api/db/grants.sql`, verified by tests):

* write `stock_balances` at all;
* write the cache columns `item_serials.{status,location_id,handling_unit_id}` and `handling_units.location_id` (column-level grants);
* write `receipt_lines.received_qty`, `shipment_lines.{picked_qty,shipped_qty}`, `stock_reservations.fulfilled_qty`, or `INSERT` a reservation directly (use `reserve_stock()`);
* `UPDATE`/`DELETE`/`TRUNCATE` the ledger, or `INSERT` into `document_status_events`/`change_log`;
* call `ledger.apply_balance()` / `lock_and_check_location()` (execute revoked), alter triggers, or create objects.

`grants.sql` is idempotent and must be re-run after every migration (`GRANT ... ON ALL TABLES` only covers existing tables).

## 8. Application contract

### 8.1 Per-request transaction

```sql
BEGIN;
SELECT set_config('app.user_id', $1, true);   -- users.id (bigint, as text). `true` = local to the transaction
-- ... statements ...
COMMIT;                                       -- the pallet check runs here

```

`app.user_id` feeds the ledger actor, status events and the audit log. Movements and status events fail without it; audit rows get a `NULL` actor.

### 8.2 Posting movements

* Generate an `idempotency_key` (uuidv7) on the client per user action. On a unique violation of `ux_stock_movements_idempotency_key`, load the existing row and return it.
* **Lock order:** inside one movement the trigger already orders its two balance updates. For many movements in one transaction (receipt/pick list), **sort them by `(item_id, location_id, lot_id, handling_unit_id)` before inserting**. Retry the transaction on `40P01` (deadlock) and `40001`.
* Pallet moves: all rows of the pallet in one transaction, sharing a `move_group_id` (`SELECT nextval('ledger.seq_move_group')`).
* Corrections: post a `reversal` (it needs `reversal_of_id`; copying item/qty/lot/serial, swapped locations/pallets).
* `id` order is insertion order, not commit order: do not tail the ledger with `id > last_seen`.

### 8.3 Reading

* API payloads use `public_id`; resolve to `id` inside SQL (`... WHERE public_id = $1`), never with an extra round trip. Never serialize `id`.
* `node-postgres` returns `bigint` as a string. Keep internal ids as strings (or set a `BigInt` type parser).
* Free-text scans resolve business keys (location path, SKU, SSCC): `GET /scan/{code}`.

### 8.4 Error mapping

| Signal | Meaning |
| --- | --- |
| `ck_qty_non_negative` (`23514`) | insufficient stock at the source |
| `ux_stock_movements_idempotency_key` (`23505`) | replay: return the original result |
| `ux_stock_movements_reversal_of` (`23505`) | already reversed |
| `ck_location_hierarchy`, `ck_code_format` (`23514`) | invalid location tree/code |
| `ux_locations_path` (`23505`) | code already used under this parent |
| `ux_user_roles_scope`, `ux_stock_reservations_serial_open` (`23505`) | duplicate grant / serial already reserved |
| `42501` from a movement | moving out of an inactive location needs `movement.override` |
| `0A000` | inter-warehouse transfer (not supported yet) |
| `P0001` from `reserve_stock` | not enough available stock |
| `23001` | append-only violation (bug) |
| `ck_picked_qty`, `ck_shipped_qty` | over-pick / ship more than picked |
| `fk_*` composite FKs | wrong role/flow/item combination |

## 9. Operations

Setup order for a new database:

1. Roles: `db/roles/dev/01_roles.sql` runs automatically on the first start of an empty Docker volume (dev passwords). Other environments: create the same roles with real secrets.
2. Schema: run `pnpm db:up` (`dbmate` against `MIGRATION_DATABASE_URL` as `wms_owner`, writing `packages/api/db/schema.sql`).
3. Grants: `psql "$MIGRATION_DATABASE_URL" -v ON_ERROR_STOP=1 -f packages/api/db/grants.sql`.
4. Types & lint: run `pnpm db:lint` (`squawk`) and `pnpm db:codegen` (`kysely-codegen`) as needed.

Notes:

* `docker-entrypoint-initdb.d` scripts run only on an empty data directory. After switching the image from 18 to 19, an existing dev volume may still hold the old cluster (the image keeps data in a per-major-version directory): use `docker compose down -v` for a clean dev start, otherwise the init scripts won't run.
* Grants live outside `dbmate` migrations on purpose so they can be re-applied idempotently after any DDL change.
* `ltree` is a trusted extension, so the database owner can create it.
* Run the reconciliation query ([4.2](https://www.google.com/search?q=%2342-balances)) in CI or as a nightly job.

## 10. Deferred

Inter-warehouse transfers (in-transit stock), dock doors and appointment scheduling, location-level allocation / `pick_tasks`, nested handling units (cartons), status-based holds, cycle counts (`stock_counts`), stock ownership (3PL), multi-tenancy, a PO table, `pg_trgm` search.

## Appendix A: column reference (generated)

Generated from the live PostgreSQL 19 schema (`wms_hub`) after applying migrations. Constraints, indexes and triggers: see the migration SQL and `packages/api/db/schema.sql`.

### `audit.change_log`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `table_name` | text | no |  |
| `action` | text | no |  |
| `row_id` | bigint | yes |  |
| `row_public_id` | uuid | yes |  |
| `row_key` | text | yes |  |
| `old_data` | jsonb | yes |  |
| `new_data` | jsonb | yes |  |
| `actor_id` | bigint | yes |  |
| `occurred_at` | timestamp with time zone | no | `now()` |

### `ledger.document_status_events`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `receipt_id` | bigint | yes |  |
| `shipment_id` | bigint | yes |  |
| `from_status` | text | yes |  |
| `to_status` | text | no |  |
| `actor_id` | bigint | no |  |
| `occurred_at` | timestamp with time zone | no | `now()` |

### `ledger.stock_movements`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `item_id` | bigint | no |  |
| `lot_id` | bigint | yes |  |
| `serial_id` | bigint | yes |  |
| `from_location_id` | bigint | yes |  |
| `to_location_id` | bigint | yes |  |
| `from_handling_unit_id` | bigint | yes |  |
| `to_handling_unit_id` | bigint | yes |  |
| `qty` | numeric(18,4) | no |  |
| `movement_type` | ledger.movement_type | no |  |
| `reason_code` | ledger.movement_reason | yes |  |
| `receipt_line_id` | bigint | yes |  |
| `shipment_line_id` | bigint | yes |  |
| `move_group_id` | bigint | no | `nextval('ledger.seq_move_group'::regclass)` |
| `idempotency_key` | uuid | yes |  |
| `reversal_of_id` | bigint | yes |  |
| `actor_id` | bigint | no |  |
| `occurred_at` | timestamp with time zone | no | `now()` |
| `created_at` | timestamp with time zone | no | `now()` |

### `public.handling_units`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `warehouse_id` | bigint | no |  |
| `code` | text | no |  |
| `type` | handling_unit_type | no |  |
| `status` | handling_unit_status | no | `'active'::handling_unit_status` |
| `location_id` | bigint | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.item_serials`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `item_id` | bigint | no |  |
| `item_tracking` | item_tracking | no | `generated 'serial'::item_tracking` |
| `serial_no` | text | no |  |
| `lot_id` | bigint | yes |  |
| `status` | serial_status | no | `'registered'::serial_status` |
| `location_id` | bigint | yes |  |
| `handling_unit_id` | bigint | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.item_uoms`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `item_id` | bigint | no |  |
| `uom_id` | bigint | no |  |
| `factor` | numeric(18,6) | no |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.items`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `sku` | text | no |  |
| `name` | text | no |  |
| `description` | text | yes |  |
| `base_uom_id` | bigint | no |  |
| `tracking` | item_tracking | no | `'none'::item_tracking` |
| `weight_kg` | numeric(12,4) | yes |  |
| `length_mm` | numeric(12,2) | yes |  |
| `width_mm` | numeric(12,2) | yes |  |
| `height_mm` | numeric(12,2) | yes |  |
| `is_active` | boolean | no | `true` |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.locations`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `warehouse_id` | bigint | no |  |
| `code` | text | no |  |
| `name` | text | no |  |
| `type` | location_type | no |  |
| `purpose` | location_purpose | yes |  |
| `path` | ltree | no |  |
| `parent_id` | bigint | yes |  |
| `address` | text | yes |  |
| `description` | text | yes |  |
| `capacity` | numeric(12,4) | yes |  |
| `uom_id` | bigint | yes |  |
| `is_active` | boolean | no | `true` |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.lots`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `item_id` | bigint | no |  |
| `item_tracking` | item_tracking | no | `generated 'lot'::item_tracking` |
| `lot_no` | text | no |  |
| `manufactured_on` | date | yes |  |
| `expires_on` | date | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.partner_roles`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `partner_id` | bigint | no |  |
| `role` | partner_role | no |  |
| `created_at` | timestamp with time zone | no | `now()` |

### `public.partners`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `code` | text | no |  |
| `name` | text | no |  |
| `tax_id` | text | yes |  |
| `address` | text | yes |  |
| `contact_name` | text | yes |  |
| `contact_email` | text | yes |  |
| `contact_phone` | text | yes |  |
| `is_active` | boolean | no | `true` |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.permissions`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `name` | text | no |  |
| `description` | text | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.receipt_containers`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `receipt_id` | bigint | no |  |
| `container_no` | text | no |  |
| `seal_no` | text | yes |  |
| `container_type` | text | yes |  |
| `free_time_until` | date | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.receipt_international`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `receipt_id` | bigint | no |  |
| `flow` | document_flow | no | `generated 'international'::document_flow` |
| `carrier_id` | bigint | yes |  |
| `carrier_role` | partner_role | no | `generated 'carrier'::partner_role` |
| `bl_no` | text | yes |  |
| `vessel_name` | text | yes |  |
| `voyage_no` | text | yes |  |
| `port_of_loading` | text | yes |  |
| `port_of_discharge` | text | yes |  |
| `etd` | timestamp with time zone | yes |  |
| `eta` | timestamp with time zone | yes |  |
| `customs_doc_no` | text | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.receipt_lines`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `receipt_id` | bigint | no |  |
| `line_no` | smallint | no |  |
| `item_id` | bigint | no |  |
| `expected_qty` | numeric(18,4) | no |  |
| `received_qty` | numeric(18,4) | no | `0` |
| `container_id` | bigint | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.receipt_local`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `receipt_id` | bigint | no |  |
| `flow` | document_flow | no | `generated 'local'::document_flow` |
| `carrier_id` | bigint | yes |  |
| `carrier_role` | partner_role | no | `generated 'carrier'::partner_role` |
| `truck_plate` | text | yes |  |
| `driver_name` | text | yes |  |
| `delivery_note_no` | text | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.receipts`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `doc_no` | text | no | `('RCV-'::text || lpad((nextval('seq_receipt_doc_no'::regclass))::...` |
| `warehouse_id` | bigint | no |  |
| `supplier_id` | bigint | no |  |
| `supplier_role` | partner_role | no | `generated 'supplier'::partner_role` |
| `flow` | document_flow | no |  |
| `status` | receipt_status | no | `'expected'::receipt_status` |
| `expected_at` | timestamp with time zone | yes |  |
| `external_ref` | text | yes |  |
| `notes` | text | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.role_permissions`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `role_id` | bigint | no |  |
| `permission_id` | bigint | no |  |
| `created_at` | timestamp with time zone | no | `now()` |

### `public.roles`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `name` | text | no |  |
| `description` | text | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.shipment_containers`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `shipment_id` | bigint | no |  |
| `container_no` | text | no |  |
| `seal_no` | text | yes |  |
| `container_type` | text | yes |  |
| `free_time_until` | date | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.shipment_international`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `shipment_id` | bigint | no |  |
| `flow` | document_flow | no | `generated 'international'::document_flow` |
| `carrier_id` | bigint | yes |  |
| `carrier_role` | partner_role | no | `generated 'carrier'::partner_role` |
| `bl_no` | text | yes |  |
| `vessel_name` | text | yes |  |
| `voyage_no` | text | yes |  |
| `port_of_loading` | text | yes |  |
| `port_of_discharge` | text | yes |  |
| `etd` | timestamp with time zone | yes |  |
| `eta` | timestamp with time zone | yes |  |
| `customs_doc_no` | text | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.shipment_lines`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `shipment_id` | bigint | no |  |
| `line_no` | smallint | no |  |
| `item_id` | bigint | no |  |
| `qty` | numeric(18,4) | no |  |
| `picked_qty` | numeric(18,4) | no | `0` |
| `shipped_qty` | numeric(18,4) | no | `0` |
| `container_id` | bigint | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.shipment_local`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `shipment_id` | bigint | no |  |
| `flow` | document_flow | no | `generated 'local'::document_flow` |
| `carrier_id` | bigint | yes |  |
| `carrier_role` | partner_role | no | `generated 'carrier'::partner_role` |
| `truck_plate` | text | yes |  |
| `driver_name` | text | yes |  |
| `delivery_note_no` | text | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.shipments`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `doc_no` | text | no | `('SHP-'::text || lpad((nextval('seq_shipment_doc_no'::regclass)):...` |
| `warehouse_id` | bigint | no |  |
| `customer_id` | bigint | no |  |
| `customer_role` | partner_role | no | `generated 'customer'::partner_role` |
| `flow` | document_flow | no |  |
| `status` | shipment_status | no | `'draft'::shipment_status` |
| `requested_ship_at` | timestamp with time zone | yes |  |
| `external_ref` | text | yes |  |
| `notes` | text | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.stock_balances`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `item_id` | bigint | no |  |
| `location_id` | bigint | no |  |
| `lot_id` | bigint | yes |  |
| `handling_unit_id` | bigint | yes |  |
| `qty` | numeric(18,4) | no | `0` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.stock_reservations`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `shipment_line_id` | bigint | no |  |
| `item_id` | bigint | no |  |
| `lot_id` | bigint | yes |  |
| `serial_id` | bigint | yes |  |
| `qty` | numeric(18,4) | no |  |
| `fulfilled_qty` | numeric(18,4) | no | `0` |
| `status` | reservation_status | no | `'active'::reservation_status` |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.uoms`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `code` | text | no |  |
| `name` | text | no |  |
| `dimension` | uom_dimension | no |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

### `public.user_roles`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `user_id` | bigint | no |  |
| `role_id` | bigint | no |  |
| `warehouse_id` | bigint | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |

### `public.users`

| Column | Type | Null | Default |
| --- | --- | --- | --- |
| `id` | bigint | no | `identity` |
| `public_id` | uuid | no | `uuidv7()` |
| `email` | character varying(254) | no |  |
| `password_hash` | text | no |  |
| `first_name` | text | no |  |
| `last_name` | text | no |  |
| `deleted_at` | timestamp with time zone | yes |  |
| `created_at` | timestamp with time zone | no | `now()` |
| `updated_at` | timestamp with time zone | no | `now()` |

## Appendix B: changes vs the earlier WIP schema

Bugs fixed:

* `trg_locations_propagate_path` was `AFTER UPDATE OF path`: it **never fired**, because `path` is changed by the BEFORE trigger and column-specific triggers ignore that. Subtrees were never rewritten. Now `AFTER UPDATE ... WHEN (path changed AND pg_trigger_depth() = 0)`; the depth guard also stops the per-descendant re-firing.
* `ux_locations_path_active` and `check_user_roles_warehouse_type()` referenced the dropped `locations.deleted_at`.
* No code charset check (`text2ltree` failed with an opaque error), no hierarchy rules (a bin could be a root), race between a parent rename and a child insert (now `FOR SHARE` on the parent).
* Root warehouse `warehouse_id` self-reference on `INSERT` now backfilled via `sync_root_warehouse_id()` (`trg_locations_sync_root_warehouse`).
* `reserve_stock()` now validates serial `item_id`, `status = 'in_stock'`, optional `lot_id`, and `locations.warehouse_id` against the shipment's warehouse.
* Missing FK indexes (`user_roles.role_id/warehouse_id`, `role_permissions.permission_id`, `locations.parent_id/uom`), `role_permissions` PK, `user_roles` PK.
* `capacity` without a unit and non-positive capacity were allowed.

Design changes:

* `capacity_units` merged into `uoms` (with `dimension`). `locations.capacity_unit_id` → `uom_id`.
* Sibling-unique `code` partial indexes replaced by `UNIQUE (path)` (+ index on `parent_id`).
* `user_has_role` → `user_has_permission`. `check_user_roles_warehouse_type` → generic `check_is_warehouse(col)`.
* `user_roles`: one `UNIQUE NULLS NOT DISTINCT` instead of two partial indexes; surrogate `id` + `public_id`; `role_id` is now `RESTRICT` (was `CASCADE`) so deleting a role in use fails instead of silently revoking access.
* ids: `roles`/`permissions` `int` → `bigint`; every `public_id` default `uuidv4()` → `uuidv7()`.
* New: `ledger` and `audit` schemas, master data, partners, documents, handling units, stock model, views, grants and roles.

Files removed from the old directory: `tables/capacity_units.sql`, `functions/check_user_roles_warehouse_type.sql`, `functions/user_has_role.sql`.
