-- atlas:import ../public.sql
-- atlas:import ../tables/items.sql
-- atlas:import ../tables/uoms.sql

-- NOTE: an item can only be converted into UoMs of the same dimension as its base UoM
-- (1 box = 12 pcs is fine, 1 box = 5 kg is not)
CREATE OR REPLACE FUNCTION check_item_uom_dimension()
RETURNS trigger AS $$
BEGIN
  IF (SELECT dimension FROM uoms WHERE id = NEW.uom_id) IS DISTINCT FROM (
    SELECT u.dimension FROM items i JOIN uoms u ON u.id = i.base_uom_id WHERE i.id = NEW.item_id
  ) THEN
    RAISE EXCEPTION 'uom % has a different dimension than the base uom of item %', NEW.uom_id, NEW.item_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
