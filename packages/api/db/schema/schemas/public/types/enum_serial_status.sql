-- atlas:import ../public.sql

-- registered: known (e.g. on a receipt) but not received yet. Moved by the ledger only, see apply_stock_movement()
CREATE TYPE serial_status AS ENUM ('registered', 'in_stock', 'shipped', 'returned', 'scrapped');
