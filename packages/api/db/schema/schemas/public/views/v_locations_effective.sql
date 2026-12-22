-- atlas:import ../public.sql
-- atlas:import ../tables/locations.sql

-- NOTE: a location is only usable when it AND all its ancestors are active
-- (a zone in maintenance blocks every bin below it). `purpose` is resolved from the zone ancestor.
-- is_active is not cascaded down by trigger on purpose: re-activating a zone must not
-- re-activate bins that were deactivated individually.
CREATE VIEW v_locations_effective AS
SELECT
  l.id,
  l.public_id,
  l.warehouse_id,
  l.parent_id,
  l.type,
  l.code,
  l.path,
  l.is_active,
  (
    SELECT bool_and(a.is_active) FROM locations AS a
    WHERE a.path @> l.path
  ) AS is_effectively_active,
  (
    SELECT z.purpose FROM locations AS z
    WHERE z.type = 'zone' AND z.path @> l.path
  ) AS purpose
FROM locations AS l;
