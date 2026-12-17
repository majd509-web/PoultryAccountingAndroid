# Production backup and restore plan

**Status: design specification only. No live database, storage bucket, encryption key, scheduled job or restore target is connected yet.**

## Backup architecture

1. PostgreSQL is the authoritative database. Android devices never act as the master database.
2. A dedicated backup runner, isolated from the Android app and public API, runs PostgreSQL-native logical backups and, where the chosen managed provider supports it, relies on provider snapshots / point-in-time recovery for disaster recovery.
3. Backup output is streamed to encrypted object storage in a separate account or project. The storage bucket must have versioning/object lock where available and deny public access.
4. Each backup records database identifier, schema migration version, start/end timestamps, byte size, SHA-256 checksum, encryption key identifier, backup type, and verification state.
5. Encryption keys are held in a managed secret/KMS service. Keys are not stored in Git, Android assets, SQL rows, or backup object metadata.
6. Scheduled policy: daily encrypted logical backup, weekly full restore drill to an isolated database, and provider-native point-in-time recovery according to the selected plan. Retention is configurable by the company and must be agreed before production.

## Restore safety

1. Restore is never executed from an ordinary user or Android device session.
2. Require a dedicated administrator permission, recent re-authentication, explicit confirmation of the target database, and a recorded reason.
3. Verify object checksum and decryptability before starting.
4. Restore to a new isolated database first; never overwrite the live database as the first step.
5. Run schema migration checks, row counts, foreign-key checks, journal debit/credit reconciliation, inventory-to-GL reconciliation, and application smoke tests.
6. Only after an authorized cutover decision may the restored database become the production target.
7. Record the operator, backup ID, target, validation output, timestamps and final decision in an immutable audit log.

## Required infrastructure before this is operational

- Managed PostgreSQL provider and production database.
- Private network path / connection pooling from API to PostgreSQL.
- Separate backup runner with PostgreSQL client tools.
- Private object storage bucket in a separate failure domain.
- Managed encryption key and rotation policy.
- Scheduler, alerting and monitoring.
- A separate restore-test database.
- Written recovery point objective (RPO) and recovery time objective (RTO).

## Acceptance criteria

- A backup can be created without blocking ordinary accounting transactions for an unacceptable duration.
- Checksum verification detects corrupted or truncated backup objects.
- A restore drill recreates a usable database from the stored backup.
- Trial balance is balanced after restore.
- Inventory valuation reconciles to inventory control accounts after restore.
- Sales totals, customer balances, supplier balances, shipment landed costs, and audit history match the source at the backup cutoff.
- The restore process proves that the application can reconnect to the restored database.
- A backup is not labelled RESTORE_TESTED until an isolated restore and validation suite actually succeeds.

## Controlled transaction reset

Migration 009 adds `eastern_reset_operational_data(actor, backup_run_id, confirmation, reason)`.

- The function runs as SECURITY INVOKER and its execute privilege is revoked from PUBLIC. Deployment must grant EXECUTE only to the trusted API database role after the API's authorization design has been reviewed.
- The caller must be an active user with the `RESET_OPERATIONAL_DATA` permission.
- The caller must supply the exact confirmation phrase and a documented reason.
- A completed encrypted backup with a storage object reference and a valid SHA-256 checksum is mandatory.
- The reset uses one PostgreSQL TRUNCATE transaction without CASCADE. Any unlisted foreign-key dependency aborts the entire reset.
- It clears operational documents, shipment transactions, stock movements, vessel movements, transport trips, advances, expenses, cash transfers, journal entries and related operational alerts.
- It preserves master data (items, categories, units, accounts, counterparties, warehouses, cash-account definitions), users/roles/permissions, alert and pricing rules, backup history, and audit history.
- A new immutable audit event records the actor, reason, backup ID and deleted-row counts.

The API must require recent administrator re-authentication, idempotency protection and a fresh verified backup before invoking the database function. It must not expose direct database credentials to Android clients.

## Current implementation boundary

Migration 009 and the API contract are repository artifacts only. The PostgreSQL server, backup runner, object storage, KMS encryption, authenticated API and restore environment are not deployed. The reset button therefore reports that no action was performed while the server bridge is absent. Backup and restore controls likewise remain visibly non-operational until the real infrastructure is connected.

Acceptance scenarios are in `tests/controlled_reset_backup_restore_acceptance.md`.
