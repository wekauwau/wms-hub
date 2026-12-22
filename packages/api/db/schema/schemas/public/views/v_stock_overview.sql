-- atlas:import ../public.sql
-- atlas:import v_locations_effective.sql
-- atlas:import v_incoming.sql
-- atlas:import ../tables/stock_balances.sql
-- atlas:import ../tables/stock_reservations.sql
-- atlas:import ../tables/shipment_lines.sql
-- atlas:import ../tables/shipments.sql

-- NOTE: per (warehouse, item), base UoM.
-- on_hand     = everything physically there
-- storable    = on-hand in effectively active `storage` locations
-- unavailable = on_hand - storable (receiving/shipping staging, quarantine, inactive locations)
-- reserved    = open reservations not yet picked
-- available   = storable - reserved   (negative = oversubscribed)
-- incoming    = open receipt lines
-- atp         = available + incoming
CREATE VIEW v_stock_overview AS
WITH bal AS (
  SELECT
    le.warehouse_id,
    b.item_id,
    sum(b.qty) AS on_hand,
    coalesce(sum(b.qty) FILTER (WHERE le.purpose = 'storage' AND le.is_effectively_active), 0) AS storable
  FROM stock_balances AS b
  INNER JOIN v_locations_effective AS le ON b.location_id = le.id
  WHERE b.qty > 0
  GROUP BY le.warehouse_id, b.item_id
),

res AS (
  SELECT
    s.warehouse_id,
    r.item_id,
    sum(r.qty - r.fulfilled_qty) AS reserved
  FROM stock_reservations AS r
  INNER JOIN shipment_lines AS sl ON r.shipment_line_id = sl.id
  INNER JOIN shipments AS s ON sl.shipment_id = s.id
  WHERE r.status IN ('active', 'short')
  GROUP BY s.warehouse_id, r.item_id
),

inc AS (
  SELECT
    warehouse_id,
    item_id,
    sum(remaining_qty) AS incoming
  FROM v_incoming
  GROUP BY warehouse_id, item_id
),

keys AS (
  SELECT
    warehouse_id,
    item_id
  FROM bal
  UNION
  SELECT
    warehouse_id,
    item_id
  FROM res
  UNION
  SELECT
    warehouse_id,
    item_id
  FROM inc
)

SELECT
  k.warehouse_id,
  k.item_id,
  coalesce(bal.on_hand, 0) AS on_hand,
  coalesce(bal.on_hand, 0) - coalesce(bal.storable, 0) AS unavailable,
  coalesce(res.reserved, 0) AS reserved,
  coalesce(bal.storable, 0) - coalesce(res.reserved, 0) AS available,
  coalesce(inc.incoming, 0) AS incoming,
  coalesce(bal.storable, 0) - coalesce(res.reserved, 0) + coalesce(inc.incoming, 0) AS atp
FROM keys AS k
LEFT JOIN bal ON k.warehouse_id = bal.warehouse_id AND k.item_id = bal.item_id
LEFT JOIN res ON k.warehouse_id = res.warehouse_id AND k.item_id = res.item_id
LEFT JOIN inc ON k.warehouse_id = inc.warehouse_id AND k.item_id = inc.item_id;
