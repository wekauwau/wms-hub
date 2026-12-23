-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../functions/check_is_warehouse.sql
-- atlas:import ../functions/log_document_status.sql
-- atlas:import ../types/enum_document_flow.sql
-- atlas:import ../types/enum_partner_role.sql
-- atlas:import ../types/enum_shipment_status.sql
-- atlas:import locations.sql
-- atlas:import partner_roles.sql

CREATE SEQUENCE seq_shipment_doc_no;

-- NOTE: `status` transitions are logged by trigger into ledger.document_status_events (who/when).
-- Documents with history are cancelled, not deleted (the events FK is RESTRICT).
CREATE TABLE shipments (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  doc_no text NOT NULL UNIQUE DEFAULT ('SHP-' || lpad(nextval('seq_shipment_doc_no')::text, 6, '0')), -- gaps are fine
  warehouse_id bigint NOT NULL REFERENCES locations ON DELETE RESTRICT,
  customer_id bigint NOT NULL,
  -- NOTE: constant, only here so the composite FK below enforces the partner role
  customer_role partner_role NOT NULL GENERATED ALWAYS AS ('customer') STORED,
  flow document_flow NOT NULL, -- immutable once a detail row exists (composite FK from the detail tables)
  status shipment_status NOT NULL DEFAULT 'draft',
  requested_ship_at timestamptz, -- requested departure
  external_ref text, -- ERP/PO/SO number
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT fk_shipments_customer FOREIGN KEY (customer_id, customer_role) REFERENCES partner_roles (partner_id, role),
  -- NOTE: target of the composite FKs from the local/international detail tables
  CONSTRAINT ux_shipments_id_flow UNIQUE (id, flow),
  CONSTRAINT ck_external_ref_length CHECK (length(external_ref) <= 100)
);

CREATE INDEX ix_shipments_warehouse ON shipments (warehouse_id);

CREATE INDEX ix_shipments_customer ON shipments (customer_id);

-- NOTE: open documents only (worklists, incoming stock)
CREATE INDEX ix_shipments_open ON shipments (warehouse_id, status) WHERE status IN ('draft', 'confirmed', 'picking', 'staged');

CREATE TRIGGER trg_shipments_check_warehouse
BEFORE INSERT OR UPDATE OF warehouse_id ON shipments
FOR EACH ROW
EXECUTE FUNCTION check_is_warehouse('warehouse_id');

CREATE TRIGGER trg_shipments_log_status
AFTER INSERT OR UPDATE OF status ON shipments
FOR EACH ROW
EXECUTE FUNCTION log_document_status();

CREATE TRIGGER trg_shipments_updated_at
BEFORE UPDATE ON shipments
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
