# الشرقية للاستيراد والتصدير — نظام ERP

**تنفيذ وإشراف: الأستاذ مجد السعيد**  
**الهاتف: 0952442472**

هذا مشروع مستقل عن تطبيق محاسبة الفروج. التطوير يجري على فرع `eastern-trading-erp` حتى لا يؤثر على المشروع السابق.

## المرحلة الحالية
- نموذج واجهات عربي RTL متجاوب للهواتف والشاشات الكبيرة.
- أقسام أولية: الرئيسية، الاستيراد، التصدير، النقل، المستودعات، شجرة الحسابات، الصناديق، التقارير، النسخ الاحتياطي، الصلاحيات.
- أرقام الأرصدة في لوحة التحكم placeholders وليست أرقاماً مالية فعلية.
- الأزرار المالية والنسخ الاحتياطي في هذه المرحلة شكلية؛ لم يتم ربطها بقاعدة بيانات أو Google Drive بعد.

## قرارات معمارية مطلوبة قبل التشغيل الحقيقي
1. قاعدة بيانات مركزية مشتركة لكل أجهزة Android، مع واجهة قابلة للتشغيل لاحقاً على Windows.
2. دفتر أستاذ مزدوج القيد، وفترات مالية، وترقيم مستندات، ومنع تعديل القيود المرحلة دون صلاحية.
3. تكلفة الشحنة موزعة على المواد وفق أساس توزيع محدد وقابل للتدقيق، مع فصل البيع من ظهر السفينة عن البيع بعد التخزين.
4. سجل مستقل للسلف وتسويتها، وعدم تسجيل السلفة كمصروف نهائي قبل تسويتها.
5. مخزون متعدد المستودعات وحركات استلام وصرف ومناقلة وجرد.
6. سعر صرف محفوظ مع كل مستند؛ لا يعاد تغيير أسعار الصرف التاريخية عند تحديث سعر اليوم.
7. صلاحيات على مستوى الوظيفة والمستودع والصندوق، وسجل تدقيق.
8. نسخ احتياطي مشفر ومجدول من قاعدة البيانات المركزية، مع اختبار الاستعادة وتكامل Google Drive عبر تفويض آمن.

## شجرة الحسابات
ستُبنى كدليل هرمي برقم حساب، اسم، حساب أب، مستوى، طبيعة، تصنيف مالي، قابلية الترحيل، عملة، وحساب رقابي عند الحاجة. الأرقام الظاهرة في النموذج توضيحية فقط ولا تدّعي مطابقة نسخة محددة من الأمين أو البازار.

## معيار القبول
لا تُعتبر أي وظيفة مكتملة حتى تنجح اختبارات محاسبية من الشراء والمصاريف والسلف والتوزيع والنقل والاستلام والبيع والتحصيل وإعداد التقارير، مع مطابقة القيود والأرصدة يدوياً.

## Android shell
A separate Android module exists at `easternapp/` with application ID `com.eastern.trading`. It loads the Arabic prototype from local assets. This is a UI shell only; it is not yet a production accounting client and currently has no authenticated API connection.

## Database draft
The first PostgreSQL schema draft is at `database/schema.sql`. It defines currencies and dated rates, hierarchical accounts, counterparties, warehouses, items, shipments, shipment landed costs and allocations, cash accounts, advances, double-entry journal tables, inventory movements, transport trips, users/roles/permissions, and audit log.

The schema is a design baseline, not a production migration. Before production, it requires review, database constraints/triggers for balanced posting and immutability, secure authentication, tenant/company scoping, row-level authorization, and end-to-end accounting tests.

## Progress update — accounting foundation

Two additive database scripts have been added after the initial schema draft:

- `database/migrations/002_operational_documents_and_posting.sql`: purchase and sales documents, advance settlements, multi-currency cash transfers, general expense documents, inter-warehouse transfers, backup-run metadata, deferred journal balancing validation, protection of posted journal entries, and a parent-account hierarchy guard.
- `database/seeds/chart_of_accounts_template.sql`: an Arabic, multi-level starter chart for assets, liabilities, equity, revenues, cost of goods sold, expenses, company cashboxes, clearing-agent advances, carrier advances, warehouse inventory, and landed-cost categories.

Important accounting boundaries:
- The chart is a company-specific starter template, not a claim to reproduce the proprietary chart of a particular Amine or Bazaar version.
- Landed cost must be allocated only to the shipment items that benefit from it. Costs not borne by the company must not be included in company inventory cost.
- An advance is a balance-sheet receivable until supported costs are settled; it is not expensed merely because cash was handed over.
- The vessel-sale route and warehouse-sale route are distinct. Inland delivery cost is included only when the company bears it and the accounting policy classifies it as inventory/sale cost.
- The database scripts have been committed but have NOT yet been applied to a live PostgreSQL server or validated by executing a full accounting integration test. Do not treat them as production-ready.


## Inventory units, valuation and movement controls

- Each item has one canonical stock unit. Mass items support KG and TONNE entry/display, with 1 TONNE = 1,000 KG. The original entered quantity and unit are retained for audit.
- New mass items default to TONNE; legacy item units are mapped from the existing Arabic unit label. Review legacy labels before applying migration 003, especially items whose unit label was blank or inaccurate.
- Migration 004 introduces immutable stock movements and moving weighted-average costing for issues. Outgoing quantities are checked under an item/warehouse transaction lock; negative stock is rejected.
- Warehouse transfers are posted atomically through `eastern_transfer_stock`, preserving the exact carrying value between warehouses.
- The valuation view derives quantity and value from posted movements. Sales posting still must connect its stock issue and journal entry in one server transaction before the end-to-end inventory/GL reconciliation is considered complete.

### Migration and verification status

- `database/migrations/003_stock_units_and_valuation.sql`: unit dictionary, item-specific unit conversion, and inventory valuation view.
- `database/migrations/004_stock_posting_and_weighted_average_cost.sql`: controlled movement posting, moving weighted-average issue cost, negative-stock prevention, movement immutability, and atomic inter-warehouse transfer.
- Acceptance scenarios: `tests/stock_units_and_valuation_acceptance.md` and `tests/inventory_weighted_average_and_transfer_acceptance.md`.
- These SQL files have been committed and statically reviewed for key structural conditions. They have NOT yet been executed against PostgreSQL; no claim is made that database integration tests or a production APK build have passed.


## Sales posting and vessel inventory foundation

- Migration 005 adds an atomic warehouse-sale posting function. It creates the stock issue using the weighted-average cost engine, writes the sales-line COGS, posts customer/revenue/COGS/inventory journal lines, marks the document posted, and writes an audit record in one database transaction.
- Migration 006 adds a separate on-vessel inventory movement ledger. Shipment items can be received in partial lots at supplier value plus capitalizable costs allocated to that shipment item. Vessel sales must identify the exact shipment item and post against its remaining quantity and carrying value.
- Warehouse and vessel sale channels are intentionally separate because on-vessel goods are not yet assigned to a physical warehouse.
- Acceptance arithmetic and rollback expectations are documented in `tests/sales_posting_end_to_end_acceptance.md`.

### Important implementation boundary

The SQL functions are database-side posting primitives, not yet exposed through an authenticated production API. No live PostgreSQL server has been provisioned or connected in this repository, and these migrations have not been executed. Therefore no claim is made that live posting, database backup/restore, Google Drive, or production authentication is operational. Those require a managed PostgreSQL deployment, a server API, secret configuration, storage credentials, and a tested restore environment.


## Central API and disaster-recovery contract

- `api/openapi.yaml` defines the intended central API contract for authentication, master data, shipments, inventory, sales posting, accounting reports and backup operations. The server URL is deliberately a placeholder until deployment.
- `operations/backup_and_restore_design.md` defines encrypted database backup, off-site storage, checksum verification, isolated restore drills and privileged production cutover controls.
- These are implementation contracts and operational requirements, not claims that an API, database host, object-storage bucket or backup scheduler has been deployed.


## Item catalogue, named shipments and stock controls

- Migration 007 adds a human-readable `shipments.display_name` separate from the unique shipment number.
- The item master is extended with category, barcode, description, manufacturer, default purchase/sales units and fractional-quantity policy. The same item IDs are intended to be reused in purchases, sales, shipments, counts and transfers.
- `eastern_stock_by_warehouse` provides a full active item-by-warehouse grid, including zero-stock combinations, quantity, average cost and carrying value. `eastern_stock_source_options` ranks candidate warehouses by ability to fulfill a requested quantity and reports shortfalls; `eastern_stock_reorder_status` shows effective per-warehouse reorder thresholds and replenishment quantities.
- `stock_alert_rules` supports a global item threshold or a warehouse-specific threshold. A specific warehouse rule takes precedence; disabling it suppresses that warehouse's alert without deleting its threshold. Crossing below the threshold creates an auditable event.
- `eastern_preview_sales_margin` estimates below-cost sales before posting. The database posting guard recalculates from actual posted COGS, records a warning, and can optionally block below-cost sales through `sales_pricing_settings`. Default policy warns without blocking.
- Acceptance cases are documented in `tests/item_catalog_stock_alerts_acceptance.md`.

**Verification boundary:** these are migration definitions and test cases. They have not yet been executed against a live PostgreSQL instance; production notifications still require the authenticated API and client notification delivery.


## Purchase and sales line units

- Migration 008 preserves the operator-entered quantity and unit on every purchase and sales line, while keeping `quantity` normalized to the item's canonical stock unit.
- Prices remain per entered unit and line totals remain in document currency. The same canonical quantity is used by stock costing and sale posting.
- New mass items automatically receive KG/TONNE conversion records. Each item can choose its own default purchase and sales entry units from enabled conversions.
- Acceptance cases include TONNE and KG entries, unit conversion, item unit validation and preservation of original entered values.

## Branding and Android launcher

- The Android application label is `الشرقية للاستيراد والتصدير`.
- A custom navy/gold maritime trade icon is defined in `easternapp/src/main/res/drawable/ic_eastern_launcher.xml`; the SVG source is `brand/eastern_launcher_icon.svg`.
- The same emblem is used in the Arabic RTL prototype header.

## Controlled reset and disaster recovery

- Migration 009 provides a permission-gated transactional reset of operational records. It requires an active authorized user, exact typed confirmation, a reason and a completed encrypted backup with a valid SHA-256 checksum.
- The reset preserves item and account master data, users and roles, warehouses, counterparties, alert rules, backup history and audit history. It records the deleted-row counts and backup reference in the audit log.
- The reset function is SECURITY INVOKER and EXECUTE is revoked from PUBLIC. The deployment must grant execution only to the trusted API database role after authorization is configured.
- The UI will not pretend to reset or back up data while the server connection is absent. The Android app must call the authenticated API; no client-side direct deletion is allowed.
- Backup and restore endpoints are defined in the API contract, but real encrypted backups, cloud storage, KMS, scheduler and isolated restore are not operational until infrastructure is deployed.
- See `operations/backup_and_restore_design.md` and `tests/controlled_reset_backup_restore_acceptance.md`.

**Important:** this repository contains the Android UI shell, SQL migration definitions and API contract. It does not yet contain a deployed production PostgreSQL service or a working backup/restore service.

## PostgreSQL API and demo validation

- `server/` contains the Node.js 22 + Fastify API, PostgreSQL connection pool, JWT login, permission checks, migration runner and admin bootstrap.
- `docker-compose.yml` provides a local PostgreSQL 16 + API environment for development.
- Migrations are applied in numeric order from the base schema through migration 012, including the landed-cost allocation functions and shipment profitability views.
- `scripts/seed-demo.js` creates an isolated training dataset for automated testing only: import, landed cost, vessel receipt/sale, warehouse purchase/receipt/sale, transfer, transport, advance, expense and multi-currency cash transfer.
- `scripts/verify-demo.js` checks warehouse and vessel stock valuation and posted journal balance.
- The PostgreSQL CI workflow runs the migrations and API authentication tests against an ephemeral PostgreSQL 16 service. It does not create a persistent company database.
- The Android screenshot workflow launches the APK in an emulator, connects to the isolated API, logs in with a CI-only user and captures real screen images populated from the training database. Those images are clearly training data, not company records.

## Accounting design note — vessel inventory

Migration 011 adds a dedicated vessel inventory control account to each item, defaulting to chart account 11302. Warehouse inventory remains in account 11301. Vessel-sale posting credits the vessel control account, not the warehouse account.
