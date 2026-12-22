-- atlas:import ../public.sql

CREATE TYPE location_type AS ENUM ('warehouse', 'zone', 'aisle', 'shelf', 'bin');
-- NOTE: declaration order matters: a child's type must sort after its parent's (see set_location_path())
