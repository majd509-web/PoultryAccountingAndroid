# Inventory costing and transfer acceptance tests

These are expected results for execution against a PostgreSQL staging database after migrations 003 and 004. This document is a test specification, not a claim that the database has been run.

## Moving weighted-average cost

1. Receive 2.000 TONNE of an item into Warehouse A at USD 1,000.00 per TONNE.
   - Quantity: 2.000 TONNE.
   - Inventory value: USD 2,000.00.
2. Receive another 1.000 TONNE of the same item into Warehouse A at USD 1,300.00 per TONNE.
   - Quantity: 3.000 TONNE.
   - Inventory value: USD 3,300.00.
   - Moving average: USD 1,100.00 per TONNE.
3. Issue 500 KG from Warehouse A.
   - Canonical issue quantity: 0.500 TONNE.
   - Cost of issue: USD 550.00.
   - Remaining quantity: 2.500 TONNE / 2,500 KG.
   - Remaining inventory value: USD 2,750.00.
   - Remaining average: USD 1,100.00 per TONNE.

## Warehouse transfer

4. Transfer 1.000 TONNE from Warehouse A to Warehouse B.
   - Source quantity decreases by 1.000 TONNE.
   - Destination quantity increases by 1.000 TONNE.
   - Both sides carry the same USD 1,100.00 unit cost.
   - Transfer total cost: USD 1,100.00.
   - Combined inventory value across both warehouses is unchanged.
5. The same transfer source must not be posted twice.
6. If destination posting fails, the transfer document and source issue must roll back in the same transaction.

## Negative stock and immutability

7. Attempt to issue more than the available warehouse quantity. Posting must fail and leave all balances unchanged.
8. Attempt to update or delete a posted movement. Posting must fail; correction must be a new reversal/adjustment workflow.
9. Attempt to use a unit not configured for the item. Posting must fail.
10. Change the UI display from KG to TONNE. The canonical stored quantity and inventory value must not change.

## General-ledger reconciliation

11. For each warehouse/item, the sum of receipt carrying values less issue carrying values must equal the inventory valuation view.
12. The sum of inventory control-account balances must equal the total inventory valuation for the same cutoff date and currency.
13. A sales posting must debit cost of goods sold and credit inventory using the exact cost assigned to its stock issue, in the same database transaction. A sales document is not complete until this integration test passes.
