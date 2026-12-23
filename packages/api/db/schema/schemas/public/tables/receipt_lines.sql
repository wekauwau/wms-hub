-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql
-- atlas:import receipts.sql
-- atlas:import receipt_containers.sql
-- atlas:import items.sql

-- NOTE: no public_id: addressed through the parent (receipts.public_id + line_no)
CREATE TABLE receipt_lines (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  receipt_id bigint NOT NULL REFERENCES receipts ON DELETE CASCADE,
  line_no smallint NOT NULL,
  item_id bigint NOT NULL REFERENCES items ON DELETE RESTRICT,
  expected_qty decimal(18, 4) NOT NULL, -- base UoM. 0 allowed: unexpected extra line
  received_qty decimal(18, 4) NOT NULL DEFAULT 0, -- derived: ledger trigger
  container_id bigint,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ux_receipt_lines_line_no UNIQUE (receipt_id, line_no),
  -- NOTE: the container must belong to the same receipt
  CONSTRAINT fk_receipt_lines_container FOREIGN KEY (container_id, receipt_id)
  REFERENCES receipt_containers (id, receipt_id),
  CONSTRAINT ck_expected_qty CHECK (expected_qty >= 0),
  CONSTRAINT ck_received_qty CHECK (received_qty >= 0)
);

CREATE INDEX ix_receipt_lines_item ON receipt_lines (item_id);

CREATE INDEX ix_receipt_lines_container ON receipt_lines (container_id) WHERE container_id IS NOT NULL;

CREATE TRIGGER trg_receipt_lines_updated_at
BEFORE UPDATE ON receipt_lines
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
