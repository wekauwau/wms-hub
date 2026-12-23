-- atlas:import ../public.sql

CREATE TYPE shipment_status AS ENUM ('draft', 'confirmed', 'picking', 'staged', 'shipped', 'cancelled');
