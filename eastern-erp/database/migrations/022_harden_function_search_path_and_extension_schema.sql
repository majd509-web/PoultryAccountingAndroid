-- Harden the two flagged routines and move pg_trgm out of the exposed schema.
CREATE SCHEMA IF NOT EXISTS extensions;
ALTER FUNCTION public.eastern_post_warehouse_sale(uuid, uuid)
  SET search_path = public, pg_temp;
ALTER FUNCTION public.eastern_reset_operational_data(uuid, uuid, text, text)
  SET search_path = public, pg_temp;
ALTER EXTENSION pg_trgm SET SCHEMA extensions;
