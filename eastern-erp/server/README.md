# Eastern ERP API service

Production API is deployed as the Supabase Edge Function `eastern-api`:

`https://qsoiiiuoubxhmgiehykv.supabase.co/functions/v1/eastern-api`

The function uses the private `SUPABASE_DB_URL` runtime environment variable to connect to managed PostgreSQL. Do not copy a database password, service-role key, or JWT signing secret into Android assets or source control.

## Authentication

- `POST /v1/auth/bootstrap-admin` is a one-time first-run route. It requires the separately issued `ADMIN_SETUP_CODE`, creates the first SYSTEM_ADMIN with all existing permissions, and consumes the code inside the same transaction.
- `POST /v1/auth/login` verifies bcrypt password hashes and issues a 20-minute HS256 token.
- Every protected request checks that the user remains active and reloads current role permissions from PostgreSQL.
- The API signing secret is read from the RLS-protected `api_runtime_config` table at cold start.

## Key routes

- `GET /health`: database connectivity and PostgreSQL version.
- `GET/POST /v1/shipments`: shipment register, customs declaration number, declared tonnage, and search.
- `GET /v1/items/:id/stock-variants`, `POST /v1/items/:id/stock-variants`: bulk and packaged presentations.
- `GET/POST /v1/packaging`: atomic bulk issue, packaged receipt, capitalized added costs, and optional cross-warehouse destination.
- `POST /v1/inventory/transfers/variant`: transfer a selected presentation while preserving carrying value.
- `GET/POST /v1/cash-vouchers`: receipts and payments with one or more offset accounts and balanced journal posting.
- `POST /v1/purchases`, `POST /v1/sales`: create draft documents.
- `POST /v1/purchases/:id/post`, `POST /v1/sales/:id/post`: atomic document posting.
- `GET /v1/stock/by-warehouse`, `GET /v1/reports/trial-balance`, `GET /v1/dashboard/summary`.

## Local API and CI

The Fastify Node service in `src/server.js` is used by GitHub Actions for repeatable PostgreSQL 16 integration tests and Android emulator screenshot capture. Production Android clients use the deployed Supabase Edge Function. Keep the two implementations aligned when changing endpoint contracts.

## Deployment and tests

The production database is PostgreSQL 17.12. All public business tables have RLS enabled, and direct table privileges are revoked from `anon` and `authenticated`. The CI workflow rebuilds migrations 001–021 on a clean PostgreSQL instance, exercises packaging/voucher accounting, tests the local API, and checks the deployed Edge API health and bootstrap protection.
