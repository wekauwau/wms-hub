-- atlas:import ../public.sql

-- NOTE: ISO 6346 container number: 3 letter owner code + category (U/J/Z/R) + 6 digit serial + check digit
-- e.g. CSQU3054383
CREATE OR REPLACE FUNCTION is_valid_container_no(p text)
RETURNS boolean AS $$
DECLARE
  -- letter values A..Z (multiples of 11 are skipped)
  letter_values constant int[] := ARRAY[10,12,13,14,15,16,17,18,19,20,21,23,24,25,26,27,28,29,30,31,32,34,35,36,37,38];
  total int := 0;
  c text;
  i int;
BEGIN
  IF p IS NULL OR p !~ '^[A-Z]{3}[UJZR][0-9]{7}$' THEN
    RETURN false;
  END IF;

  FOR i IN 1..10 LOOP
    c := substr(p, i, 1);
    IF c ~ '[A-Z]' THEN
      total := total + letter_values[ascii(c) - 64] * (2 ^ (i - 1))::int;
    ELSE
      total := total + c::int * (2 ^ (i - 1))::int;
    END IF;
  END LOOP;

  RETURN ((total % 11) % 10) = substr(p, 11, 1)::int;
END;
$$ LANGUAGE plpgsql IMMUTABLE;
