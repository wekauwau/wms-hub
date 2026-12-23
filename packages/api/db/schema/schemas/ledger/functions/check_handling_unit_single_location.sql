-- atlas:import ../ledger.sql
-- atlas:import ../../public/tables/stock_balances.sql

-- NOTE: DEFERRED constraint trigger (checked at COMMIT). A pallet move is posted as one movement
-- per item/lot inside it, so in the middle of the transaction a pallet is legitimately split
-- across two locations. At commit all of its stock must be in exactly one.
CREATE OR REPLACE FUNCTION ledger.check_handling_unit_single_location()
RETURNS trigger AS $$
DECLARE
  v_hu bigint;
BEGIN
  FOREACH v_hu IN ARRAY ARRAY[NEW.from_handling_unit_id, NEW.to_handling_unit_id] LOOP
    IF v_hu IS NOT NULL AND (
      SELECT count(DISTINCT location_id) FROM public.stock_balances
      WHERE handling_unit_id = v_hu AND qty > 0
    ) > 1 THEN
      RAISE EXCEPTION 'handling unit % holds stock in more than one location', v_hu
        USING ERRCODE = 'integrity_constraint_violation';
    END IF;
  END LOOP;
  RETURN NULL;
END;
$$ LANGUAGE plpgsql;
