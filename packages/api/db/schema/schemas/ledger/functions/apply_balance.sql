-- atlas:import ../ledger.sql
-- atlas:import ../../public/tables/stock_balances.sql

-- NOTE: helper of apply_stock_movement(). Not for direct use (EXECUTE revoked, see db/grants.sql):
-- it writes stock_balances without a ledger row.
-- Positive delta: upsert. Negative delta: UPDATE only (an INSERT ... ON CONFLICT can't be used,
-- its proposed row would already violate ck_qty_non_negative). Missing row = no stock.
CREATE OR REPLACE FUNCTION ledger.apply_balance(
  p_item_id bigint,
  p_location_id bigint,
  p_lot_id bigint,
  p_handling_unit_id bigint,
  p_delta numeric
) RETURNS void AS $$
BEGIN
  IF p_delta > 0 THEN
    INSERT INTO public.stock_balances AS b (item_id, location_id, lot_id, handling_unit_id, qty)
    VALUES (p_item_id, p_location_id, p_lot_id, p_handling_unit_id, p_delta)
    ON CONFLICT ON CONSTRAINT ux_stock_balances_key
    DO UPDATE SET qty = b.qty + EXCLUDED.qty, updated_at = now();
  ELSE
    -- NOTE: a result below zero raises ck_qty_non_negative
    UPDATE public.stock_balances
    SET qty = qty + p_delta, updated_at = now()
    WHERE item_id = p_item_id AND location_id = p_location_id
      AND lot_id IS NOT DISTINCT FROM p_lot_id
      AND handling_unit_id IS NOT DISTINCT FROM p_handling_unit_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'insufficient stock: item % has no stock at location % (lot %, handling unit %)',
        p_item_id, p_location_id, p_lot_id, p_handling_unit_id
        USING ERRCODE = 'check_violation', CONSTRAINT = 'ck_qty_non_negative',
              SCHEMA = 'public', TABLE = 'stock_balances';
    END IF;
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp;
