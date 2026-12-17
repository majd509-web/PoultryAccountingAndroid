BEGIN;
REVOKE EXECUTE ON FUNCTION public.eastern_default_sales_line_variant() FROM PUBLIC,anon,authenticated;
REVOKE EXECUTE ON FUNCTION public.eastern_seed_bulk_stock_variant() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.eastern_default_sales_line_variant() TO service_role;
GRANT EXECUTE ON FUNCTION public.eastern_seed_bulk_stock_variant() TO service_role;
COMMIT;