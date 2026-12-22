-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql

-- NOTE: one table for every external party, roles live in `partner_roles`
-- (a company is often supplier AND customer). Not like `locations`: partners are flat
-- and share the same attributes.
CREATE TABLE partners (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  code text NOT NULL UNIQUE,
  name text NOT NULL,
  tax_id text, -- NPWP
  address text,
  contact_name text,
  contact_email text,
  contact_phone text,
  is_active boolean NOT NULL DEFAULT TRUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_code_format CHECK (code ~ '^[A-Z0-9_-]+$' AND length(code) <= 50),
  CONSTRAINT ck_name_length CHECK (length(name) <= 255),
  CONSTRAINT ck_tax_id_length CHECK (length(tax_id) <= 50),
  CONSTRAINT ck_address_length CHECK (length(address) <= 500),
  CONSTRAINT ck_contact_email_lowercase CHECK (contact_email = lower(contact_email))
);

CREATE TRIGGER trg_partners_updated_at
BEFORE UPDATE ON partners
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
