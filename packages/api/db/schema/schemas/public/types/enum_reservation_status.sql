-- atlas:import ../public.sql

-- short: reserved quantity is no longer covered by available stock (e.g. stock was moved to quarantine)
CREATE TYPE reservation_status AS ENUM ('active', 'fulfilled', 'released', 'short');
