BEGIN;
REVOKE EXECUTE ON FUNCTION public.eastern_default_sales_line_variant() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.eastern_default_sales_line_variant() TO service_role;
COMMIT;