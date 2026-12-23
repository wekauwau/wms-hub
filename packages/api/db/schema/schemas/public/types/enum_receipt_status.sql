-- atlas:import ../public.sql

CREATE TYPE receipt_status AS ENUM ('expected', 'in_transit', 'arrived', 'receiving', 'completed', 'cancelled');
