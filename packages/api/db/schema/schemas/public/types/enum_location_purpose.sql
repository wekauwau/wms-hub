-- atlas:import ../public.sql

-- NOTE: set on zones only; bins/shelves/aisles inherit it from their zone (see v_locations_effective)
CREATE TYPE location_purpose AS ENUM ('storage', 'receiving', 'shipping', 'quarantine');
