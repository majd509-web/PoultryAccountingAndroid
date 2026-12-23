# Desktop and cold-storage implementation notes

## Verified baseline (2026-12-23)

- Windows packaging is Electron 22.3.27 with electron-builder 24.13.3 and NSIS.
- The Windows executable is built from `windows-desktop-exe`; the app HTML is `app/src/main/assets/index.html`.
- Business data is stored in browser `localStorage` under `poultry_erp_android_v1`. The Electron window loads the local HTML file, so Chromium persists this origin's local storage in the Electron profile under `app.getPath('userData')`. The app also exposes JSON backup and restore.
- The current inventory engine derives warehouse balances by replaying dated events in `calcWarehouse()`.
- Current cooling costs are not independent expenses: they are attached to a stock transfer as `coldStorageCost`, restricted by `isColdWarehouse()`, and represented by `acc_inv_cold` / `acc_cogs_cold`.
- There is no independent cold-expense entity or user workflow. This conflicts with the agreed requirement that any warehouse can receive a cooling expense, that cash is paid once, and that unallocated cooling cost remains pending when stock is zero.
- Batch conversion currently adds direct processing expenses to output unit cost through `analyzeBatch()`. The input material's cold-cost component is separately carried by the warehouse valuation engine and must not be double-counted.

## Required accounting model before implementation

1. Add dated warehouse-level cooling-expense events independent of transfers.
2. Replay cooling expenses in the same chronological warehouse event stream as receipts, issues, adjustments, and transfers.
3. On a cooling expense, add its amount to the warehouse's cooling-cost pool, even when quantity is zero (pending pool).
4. On receipts, blend the remaining cooling pool over the warehouse's new total quantity without rewriting prior issues. On issues, release the proportional cooling value at the issue date. On transfers, move the proportional remaining cooling value with the stock.
5. Keep each cash payment represented by exactly one cash-credit voucher. Do not create a second cash movement when allocating or redistributing the cooling pool.
6. Reconcile inventory asset, cooling expense, and cost-of-sales presentation so that the same cooling amount is never counted twice in net profit. Preserve historical issued/sold cost; never recompute prior sales at today's average.
7. Migrate legacy `transfers[].coldStorageCost` records without deleting them or duplicating their existing voucher payments. Keep legacy history readable and mark migrated events so the migration is idempotent.

## Tests required before release

- Expense on a non-cold warehouse is accepted.
- Expense against an empty warehouse remains pending and is allocated to later receipts.
- Example: 100 kg + 100 currency units cooling; later receipt of 100 kg; remaining cooling pool is spread over 200 kg.
- Sale/issue before a later receipt keeps its originally released cooling cost unchanged.
- Partial sale releases only the proportional pool; remaining balance stays in inventory.
- Transfer moves the proportional cooling pool to the destination warehouse.
- Cash balance changes once at expense entry and does not change during reallocation.
- Legacy transfer cooling costs do not duplicate cash vouchers after migration or repeated app launches.
- Batch direct processing expenses remain paid once and included in output cost.
- Export/import backup round-trip retains all new events and legacy data.

## Update mechanism decision

The current installer has no update client or publishing configuration. The repository is private, so a plain unauthenticated GitHub Releases download URL is not a reliable update source. Do not add a nonfunctional “Check for updates” button. A real updater requires a reachable authenticated/public update feed or a controlled update manifest/download endpoint, plus signed installer publishing and an end-to-end test that verifies localStorage and license data survive installation. Until then, distribute a full installer and require a backup before updating.

## Safety rule

All work is isolated on `fix/cold-storage-costing-and-updater`. Do not merge or publish an installer until the accounting replay, migration idempotency, backup round-trip, and Windows build have been tested.
