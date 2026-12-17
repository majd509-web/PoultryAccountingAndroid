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
