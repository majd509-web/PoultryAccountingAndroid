# Eastern Trading ERP API

Node.js 22 + Fastify + PostgreSQL 14+ API. Android clients must use this API; never expose database credentials or connect directly from the app.

## Local PostgreSQL

1. Copy `.env.example` to `.env` and replace JWT_SECRET.
2. From repository root run `docker compose -f eastern-erp/docker-compose.yml up -d db`.
3. Run `cd eastern-erp/server && npm install && npm run migrate`.
4. Create the first admin: `npm run create-admin -- admin "مدير النظام" '<strong-password-12-chars>'`.
5. Start: `npm start`; health: `GET /health`.

## Deployment

Deploy this service on a trusted server/container platform and supply DATABASE_URL, JWT_SECRET, CORS_ORIGINS and TLS. Use a least-privilege database role for runtime. Run migrations with a separate migration role. Configure a managed PostgreSQL provider and test backup/restore before production. Do not commit .env, credentials or production database URLs.

## Current API surface

Health, login, current user, accounts, counterparties, warehouses, items, shipments, warehouse stock, trial balance, shipment cost allocation, warehouse/vessel sales posting, stock transfers and protected operational reset. Purchase receipt/posting and several other operational workflows are not implemented yet; they must not be presented as complete.
