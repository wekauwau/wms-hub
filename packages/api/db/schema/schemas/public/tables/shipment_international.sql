-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../types/enum_document_flow.sql
-- atlas:import ../types/enum_partner_role.sql
-- atlas:import shipments.sql
-- atlas:import partner_roles.sql

-- NOTE: 1:1 detail of a `international` shipment. The composite FK on (id, flow) makes it impossible
-- to attach it to a shipment of the other flow (and to flip `flow` afterwards)
CREATE TABLE shipment_international (
  shipment_id bigint PRIMARY KEY,
  flow document_flow NOT NULL GENERATED ALWAYS AS ('international') STORED,
  carrier_id bigint,
  carrier_role partner_role NOT NULL GENERATED ALWAYS AS ('carrier') STORED,
  bl_no text, -- bill of lading / booking no.
  vessel_name text,
  voyage_no text,
  port_of_loading text,
  port_of_discharge text,
  etd timestamptz,
  eta timestamptz,
  customs_doc_no text, -- PIB (import) / PEB (export)
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT fk_shipment_international_shipment FOREIGN KEY (shipment_id, flow) REFERENCES shipments (id, flow) ON DELETE CASCADE,
  CONSTRAINT fk_shipment_international_carrier FOREIGN KEY (carrier_id, carrier_role) REFERENCES partner_roles (partner_id, role),
  CONSTRAINT ck_bl_no_length CHECK (length(bl_no) <= 100),
  CONSTRAINT ck_vessel_name_length CHECK (length(vessel_name) <= 100),
  CONSTRAINT ck_voyage_no_length CHECK (length(voyage_no) <= 50),
  CONSTRAINT ck_ports_length CHECK (length(port_of_loading) <= 100 AND length(port_of_discharge) <= 100),
  CONSTRAINT ck_customs_doc_no_length CHECK (length(customs_doc_no) <= 100),
  CONSTRAINT ck_etd_before_eta CHECK (etd IS NULL OR eta IS NULL OR eta >= etd)
);

CREATE INDEX ix_shipment_international_carrier ON shipment_international (carrier_id) WHERE carrier_id IS NOT NULL;

CREATE TRIGGER trg_shipment_international_updated_at
BEFORE UPDATE ON shipment_international
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
