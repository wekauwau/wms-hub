-- atlas:import ../public.sql
-- atlas:import ../tables/receipts.sql
-- atlas:import ../tables/receipt_lines.sql

-- NOTE: expected stock = open receipt lines (not stock yet, derived from documents)
CREATE VIEW v_incoming AS
SELECT
  r.warehouse_id,
  rl.item_id,
  r.id AS receipt_id,
  rl.id AS receipt_line_id,
  r.status,
  r.expected_at,
  rl.expected_qty,
  rl.received_qty,
  rl.expected_qty - rl.received_qty AS remaining_qty
FROM receipt_lines AS rl
INNER JOIN receipts AS r ON rl.receipt_id = r.id
WHERE
  r.status IN ('expected', 'in_transit', 'arrived', 'receiving')
  AND rl.expected_qty > rl.received_qty;
