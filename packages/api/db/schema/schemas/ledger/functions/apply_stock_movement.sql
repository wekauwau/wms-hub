-- atlas:import ../ledger.sql
-- atlas:import ../types/enum_movement_type.sql
-- atlas:import ../../public/types/enum_serial_status.sql
-- atlas:import ../../public/tables/stock_balances.sql
-- atlas:import ../../public/tables/stock_reservations.sql
-- atlas:import ../../public/tables/item_serials.sql
-- atlas:import ../../public/tables/handling_units.sql
-- atlas:import ../../public/tables/receipt_lines.sql
-- atlas:import ../../public/tables/shipment_lines.sql
-- atlas:import apply_balance.sql

-- NOTE: AFTER INSERT on ledger.stock_movements, same transaction as the movement.
-- SECURITY DEFINER (owned by wms_owner): wms_app has no write privilege on balances,
-- serial/handling-unit location caches or document quantities, this trigger is the only writer.
-- 1. balances (a result below zero aborts the whole transaction, ledger row included)
-- 2. serial + handling unit caches
-- 3. document quantities (received/picked/shipped) and reservation consumption
CREATE OR REPLACE FUNCTION ledger.apply_stock_movement()
RETURNS trigger AS $$
DECLARE
  v_kind ledger.movement_type;
  v_sign int := 1;
  v_remaining numeric;
  v_take numeric;
  r record;
BEGIN
  -- 1. balances: apply both sides in ONE deterministic key order (location, handling unit)
  --    so two opposite transfers can't deadlock each other
  IF NEW.from_location_id IS NOT NULL AND NEW.to_location_id IS NOT NULL
     AND (NEW.to_location_id, COALESCE(NEW.to_handling_unit_id, 0))
         < (NEW.from_location_id, COALESCE(NEW.from_handling_unit_id, 0)) THEN
    PERFORM ledger.apply_balance(NEW.item_id, NEW.to_location_id, NEW.lot_id, NEW.to_handling_unit_id, NEW.qty);
    PERFORM ledger.apply_balance(NEW.item_id, NEW.from_location_id, NEW.lot_id, NEW.from_handling_unit_id, -NEW.qty);
  ELSE
    IF NEW.from_location_id IS NOT NULL THEN
      PERFORM ledger.apply_balance(NEW.item_id, NEW.from_location_id, NEW.lot_id, NEW.from_handling_unit_id, -NEW.qty);
    END IF;
    IF NEW.to_location_id IS NOT NULL THEN
      PERFORM ledger.apply_balance(NEW.item_id, NEW.to_location_id, NEW.lot_id, NEW.to_handling_unit_id, NEW.qty);
    END IF;
  END IF;

  -- 2a. serial cache
  IF NEW.serial_id IS NOT NULL THEN
    UPDATE public.item_serials
    SET location_id = NEW.to_location_id,
        handling_unit_id = NEW.to_handling_unit_id,
        status = (CASE
          WHEN NEW.to_location_id IS NOT NULL THEN 'in_stock'
          WHEN NEW.movement_type = 'ship' THEN 'shipped'
          WHEN NEW.movement_type = 'return_to_supplier' THEN 'returned'
          WHEN NEW.movement_type = 'reversal' THEN 'registered'
          ELSE 'scrapped'
        END)::public.serial_status
    WHERE id = NEW.serial_id;
  END IF;

  -- 2b. handling unit cache: it lives where its contents are, NULL when empty/outside
  IF NEW.to_handling_unit_id IS NOT NULL THEN
    UPDATE public.handling_units SET location_id = NEW.to_location_id
    WHERE id = NEW.to_handling_unit_id AND location_id IS DISTINCT FROM NEW.to_location_id;
  END IF;
  IF NEW.from_handling_unit_id IS NOT NULL
     AND NEW.from_handling_unit_id IS DISTINCT FROM NEW.to_handling_unit_id
     AND NOT EXISTS (
       SELECT 1 FROM public.stock_balances WHERE handling_unit_id = NEW.from_handling_unit_id AND qty > 0
     ) THEN
    UPDATE public.handling_units SET location_id = NULL
    WHERE id = NEW.from_handling_unit_id AND location_id IS NOT NULL;
  END IF;

  -- 3. document quantities. A reversal undoes the quantity of the movement it reverses
  v_kind := NEW.movement_type;
  IF NEW.movement_type = 'reversal' THEN
    v_sign := -1;
    SELECT movement_type INTO v_kind FROM ledger.stock_movements WHERE id = NEW.reversal_of_id;
  END IF;

  IF NEW.receipt_line_id IS NOT NULL AND v_kind = 'receive' THEN
    UPDATE public.receipt_lines SET received_qty = received_qty + v_sign * NEW.qty
    WHERE id = NEW.receipt_line_id;
  END IF;

  IF NEW.shipment_line_id IS NOT NULL AND v_kind = 'pick' THEN
    UPDATE public.shipment_lines SET picked_qty = picked_qty + v_sign * NEW.qty
    WHERE id = NEW.shipment_line_id;
  ELSIF NEW.shipment_line_id IS NOT NULL AND v_kind = 'ship' THEN
    UPDATE public.shipment_lines SET shipped_qty = shipped_qty + v_sign * NEW.qty
    WHERE id = NEW.shipment_line_id;
  END IF;

  -- reservation consumption: a pick fulfils the line's open reservations, most specific first
  -- (a reversed pick does not re-open them: reserve again)
  IF NEW.movement_type = 'pick' AND NEW.shipment_line_id IS NOT NULL THEN
    v_remaining := NEW.qty;
    FOR r IN
      SELECT id, qty, fulfilled_qty
      FROM public.stock_reservations
      WHERE shipment_line_id = NEW.shipment_line_id
        AND status IN ('active', 'short')
        AND (lot_id IS NULL OR lot_id IS NOT DISTINCT FROM NEW.lot_id)
        AND (serial_id IS NULL OR serial_id IS NOT DISTINCT FROM NEW.serial_id)
      ORDER BY (serial_id IS NULL), (lot_id IS NULL), id
      FOR UPDATE
    LOOP
      EXIT WHEN v_remaining <= 0;
      v_take := LEAST(v_remaining, r.qty - r.fulfilled_qty);
      UPDATE public.stock_reservations
      SET fulfilled_qty = fulfilled_qty + v_take,
          status = CASE WHEN fulfilled_qty + v_take >= qty THEN 'fulfilled' ELSE status END
      WHERE id = r.id;
      v_remaining := v_remaining - v_take;
    END LOOP;
  END IF;

  RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp;
