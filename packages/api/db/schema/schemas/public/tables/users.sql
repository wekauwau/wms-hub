-- atlas:import ../public.sql
-- atlas:import ../functions/set_updated_at.sql

CREATE TABLE users (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  public_id uuid NOT NULL UNIQUE DEFAULT uuidv7(),
  email varchar(254) NOT NULL, -- RFC 5321
  password_hash text NOT NULL,
  first_name text NOT NULL,
  last_name text NOT NULL,
  deleted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT ck_email_lowercase CHECK (email = lower(email)),
  CONSTRAINT ck_password_hash_length CHECK (length(password_hash) <= 255),
  CONSTRAINT ck_first_name_length CHECK (length(first_name) <= 255),
  CONSTRAINT ck_last_name_length CHECK (length(last_name) <= 255)
);

CREATE UNIQUE INDEX ux_users_email_active
ON users (email)
WHERE deleted_at IS NULL;

CREATE TRIGGER trg_users_updated_at
BEFORE UPDATE ON users
FOR EACH ROW
EXECUTE FUNCTION set_updated_at();
