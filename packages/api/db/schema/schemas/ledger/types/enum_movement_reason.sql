-- atlas:import ../ledger.sql

CREATE TYPE ledger.movement_reason AS ENUM (
  'qc_pending', 'qc_failed', 'damaged', 'expired', 'customs_hold', 'released', 'count_correction', 'other'
);
