-- atlas:import ../public.sql
-- atlas:import items.sql
-- atlas:import lots.sql
-- atlas:import locations.sql
-- atlas:import handling_units.sql

-- NOTE: current stock = a REBUILDABLE CACHE of ledger.stock_movements.
-- Written by the ledger trigger only (wms_app has no write privilege, see db/grants.sql).
-- Reconcile: SUM of movements per key must equal `qty`.
-- Rows are kept at qty = 0 (no delete churn): queries about "what is there" filter on qty > 0.
CREATE TABLE stock_balances (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  item_id bigint NOT NULL REFERENCES items ON DELETE RESTRICT,
  location_id bigint NOT NULL REFERENCES locations ON DELETE RESTRICT,
  lot_id bigint REFERENCES lots ON DELETE RESTRICT,
  handling_unit_id bigint REFERENCES handling_units ON DELETE RESTRICT, -- NULL = loose stock
  qty decimal(18, 4) NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now(),

  -- NOTE: NULLS NOT DISTINCT: loose/no-lot rows must conflict with each other (ON CONFLICT upsert).
  -- Column order is also the lock order for writers: item, location, lot, handling unit.
  -- A PK can't be used here, PK columns can't be NULL
  CONSTRAINT ux_stock_balances_key UNIQUE NULLS NOT DISTINCT (item_id, location_id, lot_id, handling_unit_id),
  CONSTRAINT ck_qty_non_negative CHECK (qty >= 0)
);

-- NOTE: "what is in this bin" / "what is on this pallet" (item queries use the unique index).
-- Deliberately NOT partial on `qty > 0`: they also serve the FK checks (deleting a location/handling unit),
-- and a partial index can't be used for those
CREATE INDEX ix_stock_balances_location ON stock_balances (location_id);

CREATE INDEX ix_stock_balances_handling_unit ON stock_balances (handling_unit_id, location_id)
WHERE handling_unit_id IS NOT NULL;

CREATE INDEX ix_stock_balances_lot ON stock_balances (lot_id) WHERE lot_id IS NOT NULL;
