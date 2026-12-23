-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../functions/check_is_warehouse.sql
-- atlas:import ../functions/log_document_status.sql
-- atlas:import ../types/enum_document_flow.sql
-- atlas:import ../types/enum_partner_role.sql
-- atlas:import ../types/enum_receipt_status.sql
-- atlas:import locations.sql
-- atlas:import partner_roles.sql

CREATE SEQUENCE seq_receipt_doc_no;

-- NOTE: `status` transitions are logged by trigger into ledger.document_status_events (who/when).
-- Documents with history are cancelled, not deleted (the events FK is RESTRICT).
CREATE TABLE receipts (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  doc_no text NOT NULL UNIQUE DEFAULT ('RCV-' || lpad(nextval('seq_receipt_doc_no')::text, 6, '0')), -- gaps are fine
  warehouse_id bigint NOT NULL REFERENCES locations ON DELETE RESTRICT,
  supplier_id bigint NOT NULL,
  -- NOTE: constant, only here so the composite FK below enforces the partner role
  supplier_role partner_role NOT NULL GENERATED ALWAYS AS ('supplier') STORED,
  flow document_flow NOT NULL, -- immutable once a detail row exists (composite FK from the detail tables)
  status receipt_status NOT NULL DEFAULT 'expected',
  expected_at timestamptz, -- ETA of the goods
  external_ref text, -- ERP/PO/SO number
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT fk_receipts_supplier FOREIGN KEY (supplier_id, supplier_role) REFERENCES partner_roles (partner_id, role),
  -- NOTE: target of the composite FKs from the local/international detail tables
  CONSTRAINT ux_receipts_id_flow UNIQUE (id, flow),
  CONSTRAINT ck_external_ref_length CHECK (length(external_ref) <= 100)
);

CREATE INDEX ix_receipts_warehouse ON receipts (warehouse_id);

CREATE INDEX ix_receipts_supplier ON receipts (supplier_id);

-- NOTE: open documents only (worklists, incoming stock)
CREATE INDEX ix_receipts_open ON receipts (warehouse_id, status) WHERE status IN ('expected', 'in_transit', 'arrived', 'receiving');

CREATE TRIGGER trg_receipts_check_warehouse
BEFORE INSERT OR UPDATE OF warehouse_id ON receipts
FOR EACH ROW
EXECUTE FUNCTION check_is_warehouse('warehouse_id');

CREATE TRIGGER trg_receipts_log_status
AFTER INSERT OR UPDATE OF status ON receipts
FOR EACH ROW
EXECUTE FUNCTION log_document_status();

CREATE TRIGGER trg_receipts_updated_at
BEFORE UPDATE ON receipts
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
