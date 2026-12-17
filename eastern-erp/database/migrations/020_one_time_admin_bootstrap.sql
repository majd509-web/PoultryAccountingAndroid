BEGIN;
WITH setup AS (SELECT encode(gen_random_bytes(24),'hex') AS code)
INSERT INTO public.api_runtime_config(config_key,secret_value)
SELECT 'ADMIN_SETUP_CODE',code FROM setup
ON CONFLICT(config_key) DO NOTHING;
COMMIT;