# Item catalogue, shipment naming and stock alert acceptance tests

This document defines expected behavior; it is not evidence of execution on PostgreSQL.

## 1. Central item catalogue
- Create an item once with SKU, Arabic name, category, barcode (optional), description, base unit, default purchase/sales units and inventory/COGS/revenue accounts.
- The item must be selectable in purchase lines, sales lines, shipment items, stock receipts, stock issues, stock counts and transfers.
- Reusing the same SKU or non-empty barcode must be rejected.
- Inactive items must not be selectable for new transactions but must remain visible in historical reports.
- Unit conversions must preserve the item's canonical stock unit and quantity precision.

## 2. Purchase and sales units
- Create a mass item with TONNE as its canonical stock unit.
- Enter a purchase line as 2.5 TONNE; canonical line quantity must be 2.5 TONNE.
- Enter a sales line as 300 KG; canonical line quantity must be 0.3 TONNE.
- Preserve the original entered quantity and unit for document display and audit.
- Unit price is per entered unit; line total is calculated from entered quantity and entered-unit price.
- The same item conversion rules must be used by purchasing, sales, receipts, issues and transfers.
- A unit not enabled for that item must be rejected.
- A newly created mass item automatically receives its canonical unit and KG/TONNE conversion; default purchase/sales units can then be selected from enabled units.

## 3. Named shipments
- Create two shipments with unique shipment numbers and meaningful display names.
- Search by either shipment number or display name.
- Duplicate shipment numbers must be rejected.
- Renaming a draft shipment is allowed; posted shipment history must retain the approved display name or an audited amendment.

## 4. Complete stock count by warehouse
- The stock-by-warehouse view must include every active item for every active warehouse, including zero-stock combinations.
- Each row must show item, warehouse, quantity in base unit, average unit cost and inventory carrying value.
- A zero-stock combination must show quantity 0 and value 0, not disappear from the report.
- Total quantity/value by item across warehouses must reconcile to the sum of warehouse balances.
- Total inventory carrying value must reconcile to inventory control accounts after all postings.

## 5. Choosing a source warehouse
- Request 700 KG of item A.
- The source-options function converts the request into the item's base unit.
- Warehouses that can fulfill the full quantity appear before warehouses that cannot.
- Each option shows available quantity, average cost, carrying value and shortfall.
- The user can choose one warehouse or create a transfer from another warehouse with stock.
- Suggested warehouse order is advisory; the final posting function rechecks stock under transaction locks.

## 6. Threshold alert behavior
Example: Item A has 100 KG in Warehouse 1 and a minimum threshold of 20 KG.
- An issue reducing stock from 25 KG to 19 KG creates one BELOW_MINIMUM event.
- A further issue reducing 19 KG to 15 KG does not create another crossing event while stock remains below threshold.
- A receipt restoring stock to 22 KG clears the below-threshold condition implicitly; a later issue crossing below 20 KG creates a new event.
- Disabling the rule suppresses alerts but preserves its threshold.
- Re-enabling the rule restores alerts using the saved threshold.
- A warehouse-specific rule takes precedence over the global item rule, including when that specific rule is disabled.
- Threshold quantities are stored in the item's canonical base unit.

## 7. Below-cost sale controls
- The pre-posting preview compares each line's sale value in USD to the estimated current carrying cost.
- If sale value is lower, the confirmation screen must show the expected loss per line and total.
- Default policy: warn=true, block=false. The authorized user can configure a hard block separately.
- The posting transaction recalculates actual COGS; client estimates are not trusted.
- A below-cost posted line creates one auditable warning with sale value, actual cost and loss amount.
- If blocking is enabled, posting fails atomically and leaves no stock movement, journal entry or posted document.

## 8. Concurrency and integrity
- Concurrent stock issues for the same item and warehouse must serialize under the stock lock.
- Alert events must not duplicate for the same rule and movement.
- A failed sale posting must roll back its journal, stock movement, warning and document status together.


## 9. Bulk and packaged stock presentations

- Every new item receives one default BULK presentation named "دوكما".
- Create one or more PACKAGED presentations for the same item, each with a unique item-scoped code and a positive package weight (for example 25 KG or 50 KG).
- Packaged presentations must not create a second item master record or merge their quantity with bulk.
- For a source balance of 100 TONNE BULK, post a packaging operation for 50 TONNE:
  - Source warehouse BULK balance decreases to 50 TONNE.
  - Destination warehouse PACKAGED balance increases to 50 TONNE.
  - The two balances remain separate even when source and destination warehouses are the same.
- The operation must reject an inactive or unrelated presentation, an insufficient source quantity, duplicate operation number, zero/negative quantity, and invalid destination warehouse.
- The packaging cost lines must retain description, type, currency, exchange rate, amount and offset account. When the company pays a cost, the offset is the selected cash/bank GL account; when unpaid, it may be a payable account with the related party.
- Example: 50 TONNE bulk at 1,000 USD/TONNE, plus 100 USD packaging cost, creates 50 TONNE packaged stock with carrying value 50,100 USD and weighted average cost 1,002 USD/TONNE. Total inventory value increases only by the additional capitalizable cost.
- If the destination differs from the source, the operation must atomically issue bulk at its weighted average cost and receive packaged stock at source carrying value plus additional capitalized costs.
- Transfer 10 TONNE of the packaged presentation to a third warehouse; it must retain the packaged presentation and its exact carrying value.
- A warehouse sale line must select the stock presentation and calculate COGS from that presentation's moving weighted average, not from the bulk variant.
- Stock count, stock valuation, and warehouse views must display item + presentation + warehouse, including zero-stock active variants.

## 10. Cash receipt and payment vouchers

- A receipt debits the selected cash/bank account and credits the selected offset account(s).
- A payment debits the selected offset account(s) and credits the selected cash/bank account.
- The voucher may include a supplier, customer, clearing agent, carrier, employee or another party where relevant.
- The selected cash account currency must match the voucher currency.
- USD equivalent is calculated using the saved exchange rate; historical voucher values must not change when the current rate changes.
- The header total must equal the sum of detail lines in both transaction currency and USD.
- The journal must balance exactly in USD and the voucher, journal and audit record must commit atomically.
- An invalid account, currency mismatch, missing amount, duplicate voucher number or unbalanced journal must roll back the complete operation.

## 11. Customs declaration and shipment search

- Create a shipment with customs declaration number and declared quantity in TONNE.
- Search must find the shipment by shipment number, display name, customs declaration number, or declared quantity text.
- The declared quantity is metadata for shipment search and control; it must not silently post inventory or replace actual received quantities.
- Shipment names and declaration numbers remain searchable after the shipment is closed.

## 12. API-only access security

- RLS must be enabled on every public business table, including runtime configuration and packaging/voucher tables.
- Direct SELECT privileges for anon and authenticated must be false; the trusted server connection must retain the required privileges.
- The JWT signing secret must not be readable by application users or embedded in Android assets.
- Login must reject invalid credentials and inactive users; all protected endpoints must reject missing/expired tokens.
- Permission checks must be enforced server-side for packaging, receipts, payments, stock transfers, sales, purchases and operational reset.
