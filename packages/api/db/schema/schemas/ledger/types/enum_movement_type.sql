-- atlas:import ../ledger.sql

-- receive/adjust_in: from NULL (outside) -> to location
-- ship/adjust_out/scrap/return_to_supplier: from location -> to NULL (outside)
-- putaway/transfer/pick: location -> location (or pack/unpack: same location, different handling unit)
-- reversal: exact inverse of an earlier movement (reversal_of_id)
CREATE TYPE ledger.movement_type AS ENUM (
  'receive', 'putaway', 'transfer', 'pick', 'ship',
  'adjust_in', 'adjust_out', 'scrap', 'return_to_supplier', 'reversal'
);
