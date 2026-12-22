-- atlas:import ../ledger.sql
-- atlas:import ../types/enum_movement_type.sql
-- atlas:import ../../public/types/enum_item_tracking.sql
-- atlas:import ../../public/types/enum_serial_status.sql
-- atlas:import ../../public/functions/current_actor_id.sql
-- atlas:import ../../public/functions/user_has_permission.sql
-- atlas:import ../../public/tables/users.sql
-- atlas:import ../../public/tables/items.sql
-- atlas:import ../../public/tables/item_serials.sql
-- atlas:import ../../public/tables/handling_units.sql
-- atlas:import ../../public/tables/receipt_lines.sql
-- atlas:import ../../public/tables/receipts.sql
-- atlas:import ../../public/tables/shipment_lines.sql
-- atlas:import ../../public/tables/shipments.sql
-- atlas:import lock_and_check_location.sql

-- NOTE: BEFORE INSERT on ledger.stock_movements. Everything a CHECK/FK can't express:
-- actor, tracking rules, serial/handling-unit consistency, bins only, same warehouse,
-- effectively active locations, document references, reversals.
-- SECURITY DEFINER because it takes row locks (FOR SHARE/UPDATE) on public tables.
CREATE OR REPLACE FUNCTION ledger.validate_stock_movement()
RETURNS trigger AS $$
DECLARE
  v_item record;
  v_serial record;
  v_from record;
  v_to record;
  v_hu record;
  v_orig record;
  v_line record;
  v_from_wh bigint;
  v_to_wh bigint;
BEGIN
  -- actor ---------------------------------------------------------------
  NEW.actor_id := COALESCE(NEW.actor_id, public.current_actor_id());
  IF NEW.actor_id IS NULL THEN
    RAISE EXCEPTION 'actor is required: pass actor_id or SET LOCAL app.user_id'
      USING ERRCODE = 'not_null_violation', COLUMN = 'actor_id';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.users WHERE id = NEW.actor_id AND deleted_at IS NULL) THEN
    RAISE EXCEPTION 'actor % is not an active user', NEW.actor_id USING ERRCODE = 'foreign_key_violation';
  END IF;

  -- item tracking -------------------------------------------------------
  SELECT tracking INTO v_item FROM public.items WHERE id = NEW.item_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'item % not found', NEW.item_id USING ERRCODE = 'foreign_key_violation';
  END IF;

  IF v_item.tracking = 'none' AND (NEW.lot_id IS NOT NULL OR NEW.serial_id IS NOT NULL) THEN
    RAISE EXCEPTION 'item % is not lot/serial tracked', NEW.item_id USING ERRCODE = 'check_violation';
  ELSIF v_item.tracking = 'lot' AND (NEW.lot_id IS NULL OR NEW.serial_id IS NOT NULL) THEN
    RAISE EXCEPTION 'item % is lot tracked: lot_id is required, serial_id is not allowed', NEW.item_id
      USING ERRCODE = 'check_violation';
  ELSIF v_item.tracking = 'serial' AND NEW.serial_id IS NULL THEN
    RAISE EXCEPTION 'item % is serial tracked: serial_id is required', NEW.item_id
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_item.tracking = 'serial' THEN
    -- FOR UPDATE: two movements of the same unit are serialized
    SELECT status, location_id, handling_unit_id, lot_id INTO v_serial
    FROM public.item_serials
    WHERE id = NEW.serial_id AND item_id = NEW.item_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'serial % does not belong to item %', NEW.serial_id, NEW.item_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    IF NEW.lot_id IS NULL THEN
      NEW.lot_id := v_serial.lot_id;
    ELSIF NEW.lot_id IS DISTINCT FROM v_serial.lot_id THEN
      RAISE EXCEPTION 'lot_id does not match the lot of serial %', NEW.serial_id USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.from_location_id IS NOT NULL THEN
      IF v_serial.status <> 'in_stock'
         OR v_serial.location_id IS DISTINCT FROM NEW.from_location_id
         OR v_serial.handling_unit_id IS DISTINCT FROM NEW.from_handling_unit_id THEN
        RAISE EXCEPTION 'serial % is not at the given source (status %, location %, handling unit %)',
          NEW.serial_id, v_serial.status, v_serial.location_id, v_serial.handling_unit_id
          USING ERRCODE = 'check_violation';
      END IF;
    ELSIF v_serial.status = 'in_stock' THEN
      RAISE EXCEPTION 'serial % is already in stock', NEW.serial_id USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- locations -----------------------------------------------------------
  IF NEW.to_location_id IS NOT NULL THEN
    SELECT * INTO v_to FROM ledger.lock_and_check_location(NEW.to_location_id);
    v_to_wh := v_to.o_warehouse_id;
    IF v_to.o_type <> 'bin' THEN
      RAISE EXCEPTION 'stock can only be stored in bins (location % is a %)', NEW.to_location_id, v_to.o_type
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_to.o_effective_active THEN
      RAISE EXCEPTION 'location % is not active (itself or an ancestor)', NEW.to_location_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF NEW.from_location_id IS NOT NULL THEN
    SELECT * INTO v_from FROM ledger.lock_and_check_location(NEW.from_location_id);
    v_from_wh := v_from.o_warehouse_id;
    IF v_from.o_type <> 'bin' THEN
      RAISE EXCEPTION 'stock can only be stored in bins (location % is a %)', NEW.from_location_id, v_from.o_type
        USING ERRCODE = 'check_violation';
    END IF;
    -- NOTE: evacuation: stock may LEAVE an inactive location, but only with this permission
    IF NOT v_from.o_effective_active
       AND NOT public.user_has_permission(NEW.actor_id, 'movement.override', v_from_wh) THEN
      RAISE EXCEPTION 'location % is not active: moving stock out requires movement.override', NEW.from_location_id
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;

  IF NEW.from_location_id IS NOT NULL AND NEW.to_location_id IS NOT NULL
     AND v_from_wh <> v_to_wh THEN
    RAISE EXCEPTION 'inter-warehouse transfers are not supported yet' USING ERRCODE = 'feature_not_supported';
  END IF;

  -- handling units ------------------------------------------------------
  IF NEW.from_handling_unit_id IS NOT NULL THEN
    SELECT warehouse_id, status INTO v_hu FROM public.handling_units WHERE id = NEW.from_handling_unit_id;
    IF NOT FOUND OR v_hu.status <> 'active' OR v_hu.warehouse_id IS DISTINCT FROM v_from_wh THEN
      RAISE EXCEPTION 'handling unit % is unknown, retired or in another warehouse', NEW.from_handling_unit_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  IF NEW.to_handling_unit_id IS NOT NULL THEN
    SELECT warehouse_id, status INTO v_hu FROM public.handling_units WHERE id = NEW.to_handling_unit_id;
    IF NOT FOUND OR v_hu.status <> 'active' OR v_hu.warehouse_id IS DISTINCT FROM v_to_wh THEN
      RAISE EXCEPTION 'handling unit % is unknown, retired or in another warehouse', NEW.to_handling_unit_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- reversal / document references -------------------------------------
  IF NEW.reversal_of_id IS NOT NULL THEN
    SELECT item_id, lot_id, serial_id, qty, from_location_id, to_location_id,
           from_handling_unit_id, to_handling_unit_id, receipt_line_id, shipment_line_id,
           reversal_of_id, movement_type
    INTO v_orig
    FROM ledger.stock_movements WHERE id = NEW.reversal_of_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'movement % not found', NEW.reversal_of_id USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_orig.movement_type = 'reversal' THEN
      RAISE EXCEPTION 'a reversal cannot be reversed: post a new movement instead' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.item_id <> v_orig.item_id
       OR NEW.qty <> v_orig.qty
       OR NEW.lot_id IS DISTINCT FROM v_orig.lot_id
       OR NEW.serial_id IS DISTINCT FROM v_orig.serial_id
       OR NEW.from_location_id IS DISTINCT FROM v_orig.to_location_id
       OR NEW.to_location_id IS DISTINCT FROM v_orig.from_location_id
       OR NEW.from_handling_unit_id IS DISTINCT FROM v_orig.to_handling_unit_id
       OR NEW.to_handling_unit_id IS DISTINCT FROM v_orig.from_handling_unit_id THEN
      RAISE EXCEPTION 'a reversal must be the exact inverse of movement %', NEW.reversal_of_id
        USING ERRCODE = 'check_violation';
    END IF;
    -- keep the document linkage of the original (document quantities are corrected by the apply trigger)
    NEW.receipt_line_id := v_orig.receipt_line_id;
    NEW.shipment_line_id := v_orig.shipment_line_id;
  ELSE
    IF NEW.receipt_line_id IS NOT NULL THEN
      IF NEW.movement_type <> 'receive' THEN
        RAISE EXCEPTION 'only receive movements can reference a receipt line' USING ERRCODE = 'check_violation';
      END IF;
      SELECT rl.item_id, r.warehouse_id, r.status INTO v_line
      FROM public.receipt_lines rl JOIN public.receipts r ON r.id = rl.receipt_id
      WHERE rl.id = NEW.receipt_line_id;
      IF NOT FOUND OR v_line.item_id <> NEW.item_id OR v_line.warehouse_id IS DISTINCT FROM v_to_wh
         OR v_line.status = 'cancelled' THEN
        RAISE EXCEPTION 'receipt line % does not match this movement (item, warehouse or status)', NEW.receipt_line_id
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

    IF NEW.shipment_line_id IS NOT NULL THEN
      IF NEW.movement_type NOT IN ('pick', 'ship') THEN
        RAISE EXCEPTION 'only pick/ship movements can reference a shipment line' USING ERRCODE = 'check_violation';
      END IF;
      SELECT sl.item_id, s.warehouse_id, s.status INTO v_line
      FROM public.shipment_lines sl JOIN public.shipments s ON s.id = sl.shipment_id
      WHERE sl.id = NEW.shipment_line_id;
      IF NOT FOUND OR v_line.item_id <> NEW.item_id OR v_line.warehouse_id IS DISTINCT FROM v_from_wh
         OR v_line.status = 'cancelled' THEN
        RAISE EXCEPTION 'shipment line % does not match this movement (item, warehouse or status)', NEW.shipment_line_id
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp;
