-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import ../functions/is_valid_container_no.sql
-- atlas:import shipments.sql

-- NOTE: per-document rows, NOT a global container master: the same physical box
-- number comes back on many trips and the shipping line owns it, not us.
CREATE TABLE shipment_containers (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  shipment_id bigint NOT NULL REFERENCES shipments ON DELETE CASCADE,
  container_no text NOT NULL,
  seal_no text,
  container_type text, -- 20GP, 40HC, ...
  free_time_until date, -- demurrage/detention deadline
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_shipment_containers_no UNIQUE (shipment_id, container_no),
  -- NOTE: target of the composite FK from shipment_lines: "this container belongs to this shipment"
  CONSTRAINT ux_shipment_containers_id_shipment UNIQUE (id, shipment_id),
  CONSTRAINT ck_container_no CHECK (is_valid_container_no(container_no)),
  CONSTRAINT ck_seal_no_length CHECK (length(seal_no) <= 50),
  CONSTRAINT ck_container_type_length CHECK (length(container_type) <= 20)
);

CREATE TRIGGER trg_shipment_containers_updated_at
BEFORE UPDATE ON shipment_containers
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
