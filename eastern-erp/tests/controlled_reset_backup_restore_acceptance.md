# Controlled reset and backup/restore acceptance scenarios

These are required tests, not evidence that a live database has passed them.

## 1. Reset permission and safeguards
- A user without `RESET_OPERATIONAL_DATA` cannot preview or execute reset.
- An inactive user cannot execute reset even if a role still grants the permission.
- A wrong typed confirmation is rejected.
- A missing or short reason is rejected.
- A backup that is not encrypted, not complete, has no object reference, or has an invalid SHA-256 checksum is rejected.
- The API requires recent administrator re-authentication and an idempotency key.
- The API creates and verifies a fresh backup immediately before reset and passes that backup run ID to the database function.

## 2. Reset transaction scope
Before reset, create:
- two shipments, shipment items, landed costs and allocations;
- one purchase and one sales document with multiple lines;
- stock receipts, stock issues, vessel movements and an inter-warehouse transfer;
- transport trip, advance, advance settlement, expense and cash transfer;
- posted journal entries and journal lines;
- stock alert events and below-cost margin alerts.

After an authorized reset:
- all the above operational rows are removed atomically;
- item catalogue, item categories, unit conversions, accounts, counterparties, warehouses, cash-account definitions, users, roles and permissions remain;
- stock alert rules and pricing policy remain;
- backup run history remains;
- previous audit history remains and a new reset audit event records actor, backup ID, reason and row counts;
- if any foreign-key or truncate dependency blocks reset, the transaction rolls back and no partial clearing occurs.

## 3. Idempotency and retry
- A repeated API request with the same idempotency key must return the original result, not reset a second time.
- A failed reset leaves all transaction data unchanged.
- The API must never report success until PostgreSQL commits.

## 4. Backup integrity and restore
- A backup includes the complete database, migration version, SHA-256 checksum and encryption metadata.
- Corrupt or truncated backup data fails checksum verification.
- Restore is first performed into a separate isolated database.
- The restored database passes foreign-key checks, balanced trial balance, inventory-to-GL reconciliation, party balances, shipment landed-cost reconciliation and application smoke tests.
- A production cutover requires an explicit privileged approval after the isolated restore passes.
- A reset backup must be restorable and must recover the transactions that existed immediately before reset.

## 5. Device behavior
- The Android UI never deletes records locally or bypasses the API.
- If the server is unavailable, the UI clearly reports that no reset/backup/restore action was performed.
- Only a successful server response updates the UI state.
