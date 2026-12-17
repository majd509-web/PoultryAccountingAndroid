# Stock unit and valuation acceptance test

This is a deterministic acceptance scenario for the inventory service and migration 003.
It is a test specification, not evidence that the SQL has already been executed.

## Unit conversion
- Item base unit: TONNE.
- Entered receipt: 2 TONNE.
- Expected canonical stock quantity: 2 TONNE.
- Entered issue: 500 KG.
- Conversion factor for KG to TONNE: 0.001.
- Expected canonical issue quantity: 0.500 TONNE.
- Expected remaining balance: 1.500 TONNE = 1,500 KG.

## Cost valuation
- Receipt movement cost: USD 2,400.00 for 2 TONNE.
- Issue movement cost: USD 600.00 for 0.500 TONNE.
- Expected remaining inventory value: USD 1,800.00.
- Expected average remaining cost: USD 1,200.00 per TONNE (USD 1.20 per KG).

## Multi-warehouse control
- The same item in two warehouses must produce two separate rows.
- A transfer must create equal-cost outbound and inbound movements; it must not change the combined company inventory value.
- The system must reject a unit that is not enabled for that item.
- The UI may display TONNE or KG, but it must not mutate the canonical stored quantity when the display unit changes.

## Reconciliation
- Sum of inventory valuation by warehouse must reconcile to the inventory control account in the general ledger.
- An issue must carry the actual cost assigned by the inventory costing policy; a zero or selling price must never be substituted for cost.
- Negative on-hand quantity and negative inventory value must be blocked by the posting service unless an explicitly approved exception workflow is implemented.
