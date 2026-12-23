-- atlas:import ../ledger.sql
-- atlas:import ../../public/functions/forbid_modification.sql
-- atlas:import ../../public/tables/users.sql
-- atlas:import ../../public/tables/receipts.sql
-- atlas:import ../../public/tables/shipments.sql

-- NOTE: APPEND-ONLY. Written by public.log_document_status() (trigger on receipts/shipments),
-- wms_app can only read it. Exactly one of receipt_id/shipment_id is set.
-- RESTRICT: a document with history is cancelled, not deleted.
CREATE TABLE ledger.document_status_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  receipt_id bigint REFERENCES public.receipts ON DELETE RESTRICT,
  shipment_id bigint REFERENCES public.shipments ON DELETE RESTRICT,
  from_status text, -- NULL on creation
  to_status text NOT NULL,
  actor_id bigint NOT NULL REFERENCES public.users ON DELETE RESTRICT,
  occurred_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_single_document CHECK (num_nonnulls(receipt_id, shipment_id) = 1)
);

CREATE INDEX ix_document_status_events_receipt ON ledger.document_status_events (receipt_id, id)
WHERE receipt_id IS NOT NULL;

CREATE INDEX ix_document_status_events_shipment ON ledger.document_status_events (shipment_id, id)
WHERE shipment_id IS NOT NULL;

CREATE INDEX ix_document_status_events_actor ON ledger.document_status_events (actor_id);

CREATE TRIGGER trg_document_status_events_append_only
BEFORE UPDATE OR DELETE ON ledger.document_status_events
FOR EACH ROW
EXECUTE FUNCTION public.forbid_modification();

CREATE TRIGGER trg_document_status_events_no_truncate
BEFORE TRUNCATE ON ledger.document_status_events
FOR EACH STATEMENT
EXECUTE FUNCTION public.forbid_modification();
