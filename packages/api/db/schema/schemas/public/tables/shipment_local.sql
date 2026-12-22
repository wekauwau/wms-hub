-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../types/enum_document_flow.sql
-- atlas:import ../types/enum_partner_role.sql
-- atlas:import shipments.sql
-- atlas:import partner_roles.sql

-- NOTE: 1:1 detail of a `local` shipment. The composite FK on (id, flow) makes it impossible
-- to attach it to a shipment of the other flow (and to flip `flow` afterwards)
CREATE TABLE shipment_local (
  shipment_id bigint PRIMARY KEY,
  flow document_flow NOT NULL GENERATED ALWAYS AS ('local') STORED,
  carrier_id bigint,
  carrier_role partner_role NOT NULL GENERATED ALWAYS AS ('carrier') STORED,
  truck_plate text,
  driver_name text,
  delivery_note_no text, -- surat jalan
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT fk_shipment_local_shipment FOREIGN KEY (shipment_id, flow) REFERENCES shipments (id, flow) ON DELETE CASCADE,
  CONSTRAINT fk_shipment_local_carrier FOREIGN KEY (carrier_id, carrier_role) REFERENCES partner_roles (partner_id, role),
  CONSTRAINT ck_truck_plate_length CHECK (length(truck_plate) <= 20),
  CONSTRAINT ck_driver_name_length CHECK (length(driver_name) <= 100),
  CONSTRAINT ck_delivery_note_no_length CHECK (length(delivery_note_no) <= 100)
);

CREATE INDEX ix_shipment_local_carrier ON shipment_local (carrier_id) WHERE carrier_id IS NOT NULL;

CREATE TRIGGER trg_shipment_local_updated_at
BEFORE UPDATE ON shipment_local
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
