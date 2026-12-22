-- atlas:import ../public.sql
-- atlas:import current_actor_id.sql

-- NOTE: writes receipt/shipment status transitions into the append-only ledger.
-- SECURITY DEFINER: wms_app can't insert into ledger.document_status_events itself,
-- so the events can't be forged. search_path is pinned for that reason.
CREATE OR REPLACE FUNCTION log_document_status()
RETURNS trigger AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.status = OLD.status THEN
    RETURN NULL;
  END IF;

  INSERT INTO ledger.document_status_events (receipt_id, shipment_id, from_status, to_status, actor_id)
  VALUES (
    CASE TG_TABLE_NAME WHEN 'receipts' THEN NEW.id END,
    CASE TG_TABLE_NAME WHEN 'shipments' THEN NEW.id END,
    CASE WHEN TG_OP = 'UPDATE' THEN OLD.status::text END,
    NEW.status::text,
    public.current_actor_id()
  );
  RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp;
