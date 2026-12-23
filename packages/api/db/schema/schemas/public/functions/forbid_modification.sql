-- atlas:import ../public.sql

-- NOTE: append-only guard for ledger/audit tables (row UPDATE/DELETE and statement TRUNCATE).
-- Privileges (REVOKE) are the first line of defence, this is the second one:
-- it also stops an accidental UPDATE/DELETE by a role that does have the privilege.
CREATE OR REPLACE FUNCTION forbid_modification()
RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION '%.% is append-only: % is not allowed', TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP
    USING ERRCODE = 'restrict_violation';
END;
$$ LANGUAGE plpgsql;
