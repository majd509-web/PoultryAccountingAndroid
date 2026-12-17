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
