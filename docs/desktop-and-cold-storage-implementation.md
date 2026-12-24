# Desktop and warehouse-costing implementation notes

## Current release candidate: 1.0.3

- Windows desktop wrapper: Electron 22.3.27 / electron-builder 24.13.3.
- Business data is stored in browser localStorage under `poultry_erp_android_v1`; Electron uses the local HTML origin and profile under `app.getPath('userData')`.
- Warehouse base valuation is maintained separately from cooling allocations. `stockValue`, `unitCost`, warehouse totals, and stock valuation exports use base goods cost only.
- Cooling expenses are dated warehouse events. They are tracked in a separate cooling pool for the selected beneficiary warehouse; empty-warehouse costs remain pending until stock arrives. Unconsumed cooling is redistributed when stock is received, while the cooling cost released with sold/issued stock remains fixed.
- Cooling payments are posted once to the selected cash/bank account. Cooling allocations are not added to the displayed base inventory valuation.
- Slaughter/cutting batch analysis can include direct expenses in the batch/output cost analysis, but those expenses are not added to base warehouse inventory value. Each recorded direct expense reduces the selected cash/bank account once and is posted to the independent slaughter/cutting expense account.
- Flexible conversion consumes input inventory at its base historical cost and adds output inventory at the same base cost. Direct processing expenses are separate operating expenses and must not be counted again in raw-material COGS.
- Historical USD inventory layers preserve saved exchange rates; missing historical rates are flagged rather than invented.
- Backup/restore, local installer updates, and local `.pupatch` update mechanisms exist in code. The current CI tests validate helper logic and accounting regression cases; they do not prove a real Windows installation, backup restoration, or a full end-to-end update on Windows.

## Required release tests

- Cooling cost remains separate from base stock value.
- Cooling expense on an empty warehouse remains pending and is allocated to later receipts.
- New receipts redistribute only unconsumed cooling cost.
- Sale/issue fixes the released cooling share; later receipts do not rewrite previously released cost.
- Transfers move the proportional remaining cooling pool with stock.
- Cash balance changes once at expense entry and not during allocation.
- Slaughter/cutting expenses reduce cash once and appear in the independent expense account.
- Flexible conversion expenses are not double-counted as raw-material COGS.
- Export/import backup round-trip retains all records.
- Installer and Patch update preserve data and roll back safely after an induced failure.

## Compatibility and security

Electron 22.3.27 is pinned for the historical Windows 7 compatibility requirement, but Electron 22 is end-of-life and no longer receives security fixes. Do not describe Windows 7 support as secure or guarantee runtime compatibility without a real Windows 7 test. Windows 10/11 runtime installation and update tests are also still required before production use.

## Release gate

A successful GitHub Actions build proves that the project passed the automated checks and produced installer files. It does not by itself prove accounting correctness in all workflows or successful runtime installation. Do not label the candidate a fully verified production release until real Windows installation, backup/restore, and update/rollback tests are completed.
