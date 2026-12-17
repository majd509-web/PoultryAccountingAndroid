BEGIN;
CREATE TABLE IF NOT EXISTS public.api_runtime_config(
 config_key text PRIMARY KEY,
 secret_value text NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now(),
 updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.api_runtime_config(config_key,secret_value)
VALUES('JWT_SECRET',encode(gen_random_bytes(48),'hex'))
ON CONFLICT(config_key) DO NOTHING;
ALTER TABLE public.api_runtime_config ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.api_runtime_config FROM PUBLIC,anon,authenticated;
GRANT ALL PRIVILEGES ON TABLE public.api_runtime_config TO service_role;
COMMIT;