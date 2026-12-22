-- atlas:import ../public.sql

-- none: quantity only, lot: batch/expiry traceability, serial: one row per unit (qty is always 1)
CREATE TYPE item_tracking AS ENUM ('none', 'lot', 'serial');
