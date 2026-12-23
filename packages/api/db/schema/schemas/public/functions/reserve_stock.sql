-- atlas:import ../public.sql
-- atlas:import ../views/v_locations_effective.sql
-- atlas:import ../tables/stock_balances.sql
-- atlas:import ../tables/stock_reservations.sql
-- atlas:import ../tables/shipment_lines.sql
-- atlas:import ../tables/shipments.sql
-- atlas:import ../tables/item_serials.sql

-- NOTE: the only supported way to create a reservation. Serializes reservations per (warehouse, item)
-- with an advisory lock, then checks the request against what is really available:
--   available = on-hand in effectively active storage locations - open reservations
-- Lot-specific requests are checked against that lot as well.
-- Returns the reservation id. Raises (P0001) when there is not enough available stock.
-- SECURITY DEFINER: wms_app has no INSERT privilege on stock_reservations, so the check
-- can't be bypassed with a plain INSERT. search_path is pinned for that reason.
CREATE OR REPLACE FUNCTION reserve_stock(
  p_shipment_line_id bigint,
  p_qty numeric,
  p_lot_id bigint DEFAULT NULL,
  p_serial_id bigint DEFAULT NULL
) RETURNS bigint AS $$
DECLARE
  v_line record;
  v_storable numeric;
  v_reserved numeric;
  v_lot_storable numeric;
  v_lot_reserved numeric;
  v_id bigint;
BEGIN
  SELECT sl.item_id, s.warehouse_id, s.status
  INTO v_line
  FROM shipment_lines sl
  JOIN shipments s ON s.id = sl.shipment_id
  WHERE sl.id = p_shipment_line_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'shipment line % not found', p_shipment_line_id USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_line.status IN ('shipped', 'cancelled') THEN
    RAISE EXCEPTION 'cannot reserve for a % shipment', v_line.status;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(format('reserve:%s:%s', v_line.warehouse_id, v_line.item_id), 0));

  SELECT coalesce(sum(b.qty), 0) INTO v_storable
  FROM stock_balances b
  JOIN v_locations_effective le ON le.id = b.location_id
  WHERE b.item_id = v_line.item_id AND le.warehouse_id = v_line.warehouse_id
    AND le.purpose = 'storage' AND le.is_effectively_active;

  SELECT coalesce(sum(r.qty - r.fulfilled_qty), 0) INTO v_reserved
  FROM stock_reservations r
  JOIN shipment_lines sl ON sl.id = r.shipment_line_id
  JOIN shipments s ON s.id = sl.shipment_id
  WHERE r.item_id = v_line.item_id AND s.warehouse_id = v_line.warehouse_id
    AND r.status IN ('active', 'short');

  IF p_qty > v_storable - v_reserved THEN
    RAISE EXCEPTION 'insufficient available stock for item %: requested %, available %',
      v_line.item_id, p_qty, v_storable - v_reserved;
  END IF;

  IF p_lot_id IS NOT NULL THEN
    SELECT coalesce(sum(b.qty), 0) INTO v_lot_storable
    FROM stock_balances b
    JOIN v_locations_effective le ON le.id = b.location_id
    WHERE b.item_id = v_line.item_id AND b.lot_id = p_lot_id AND le.warehouse_id = v_line.warehouse_id
      AND le.purpose = 'storage' AND le.is_effectively_active;

    SELECT coalesce(sum(r.qty - r.fulfilled_qty), 0) INTO v_lot_reserved
    FROM stock_reservations r
    JOIN shipment_lines sl ON sl.id = r.shipment_line_id
    JOIN shipments s ON s.id = sl.shipment_id
    WHERE r.item_id = v_line.item_id AND r.lot_id = p_lot_id AND s.warehouse_id = v_line.warehouse_id
      AND r.status IN ('active', 'short');

    IF p_qty > v_lot_storable - v_lot_reserved THEN
      RAISE EXCEPTION 'insufficient available stock for item % lot %: requested %, available %',
        v_line.item_id, p_lot_id, p_qty, v_lot_storable - v_lot_reserved;
    END IF;
  END IF;

  IF p_serial_id IS NOT NULL AND NOT EXISTS (
    SELECT 1
    FROM item_serials s
    JOIN locations loc ON loc.id = s.location_id
    WHERE s.id = p_serial_id
      AND s.item_id = v_line.item_id
      AND s.status = 'in_stock'
      AND loc.warehouse_id = v_line.warehouse_id
      AND (p_lot_id IS NULL OR s.lot_id = p_lot_id)
  ) THEN
    RAISE EXCEPTION 'serial % is not in stock in warehouse % for item %',
      p_serial_id, v_line.warehouse_id, v_line.item_id;
  END IF;

  INSERT INTO stock_reservations (shipment_line_id, item_id, lot_id, serial_id, qty)
  VALUES (p_shipment_line_id, v_line.item_id, p_lot_id, p_serial_id, p_qty)
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp;
