-- atlas:import ../public.sql
-- atlas:import ../types/enum_partner_role.sql
-- atlas:import partners.sql

-- NOTE: documents reference (partner_id, role) with a composite FK, so e.g. a receipt's
-- supplier must really have the `supplier` role, and the role can't be removed while in use
CREATE TABLE partner_roles (
  partner_id bigint NOT NULL REFERENCES partners ON DELETE CASCADE,
  role partner_role NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),

  PRIMARY KEY (partner_id, role)
);
