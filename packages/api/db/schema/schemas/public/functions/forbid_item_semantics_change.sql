-- atlas:import ../public.sql

-- NOTE: `tracking` and `base_uom_id` define what every stored quantity/lot/serial means.
-- Once the item is used by a movement or a document line they are frozen.
-- (lots/serials of the wrong tracking type are already blocked by composite FKs)
CREATE OR REPLACE FUNCTION forbid_item_semantics_change()
RETURNS trigger AS $$
BEGIN
  IF (NEW.tracking IS DISTINCT FROM OLD.tracking OR NEW.base_uom_id IS DISTINCT FROM OLD.base_uom_id)
     AND (
       EXISTS (SELECT 1 FROM ledger.stock_movements WHERE item_id = OLD.id)
       OR EXISTS (SELECT 1 FROM receipt_lines WHERE item_id = OLD.id)
       OR EXISTS (SELECT 1 FROM shipment_lines WHERE item_id = OLD.id)
     )
  THEN
    RAISE EXCEPTION 'tracking and base_uom_id of item % cannot change once it is used', OLD.id
      USING ERRCODE = 'integrity_constraint_violation';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
