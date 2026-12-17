# End-to-end sales posting acceptance tests

This is a test plan and expected arithmetic. It is not evidence that the migrations have been executed against PostgreSQL.

## A. Warehouse sale

### Opening stock
- Receive 2.000 TONNE of item A into Warehouse 1 at USD 1,000 / TONNE.
- Receive 1.000 TONNE of item A into Warehouse 1 at USD 1,300 / TONNE.
- Expected quantity: 3.000 TONNE.
- Expected value: USD 3,300.
- Expected moving average: USD 1,100 / TONNE.

### Sales document
- Customer control account: Accounts Receivable.
- Sale channel: WAREHOUSE.
- Warehouse: Warehouse 1.
- Quantity sold: 0.500 TONNE.
- Invoice value: USD 800.
- Expected issue cost: USD 550.
- Expected remaining stock: 2.500 TONNE.
- Expected remaining inventory value: USD 2,750.
- Expected gross profit: USD 250.

### Required journal
- Debit Accounts Receivable: USD 800.
- Credit Sales Revenue: USD 800.
- Debit Cost of Goods Sold: USD 550.
- Credit Inventory: USD 550.
- Total journal debits: USD 1,350.
- Total journal credits: USD 1,350.

### Atomicity and protection
- If stock is insufficient, the entire sale must roll back: no journal entry, no stock movement, no posted sales document.
- Repeating the posting request must not duplicate the sale or its stock movement.
- A posted sales document and its lines must reject edits/deletion.
- The journal must be balanced and immutable after posting.
- Cost of goods on the sales line must equal the related stock movement cost exactly.

## B. Vessel sale

### Shipment receipt
- Shipment item: 3.000 TONNE.
- Supplier line value: USD 3,000.
- Allocated capitalizable shipment costs: USD 600.
- Expected landed value: USD 3,600.
- Expected cost: USD 1,200 / TONNE.
- Receive in two lots: 2.000 TONNE then 1.000 TONNE.
- Total on-vessel balance: 3.000 TONNE and USD 3,600.

### Vessel sales document
- Sale channel: VESSEL; no warehouse selected.
- Sales line must reference the exact shipment item.
- Quantity sold: 0.500 TONNE.
- Invoice value: USD 800.
- Expected COGS: USD 600.
- Expected on-vessel balance: 2.500 TONNE and USD 3,000.
- Expected gross profit: USD 200.

### Required journal
- Debit Accounts Receivable: USD 800.
- Credit Sales Revenue: USD 800.
- Debit Cost of Goods Sold: USD 600.
- Credit Inventory on Vessel: USD 600.
- Total debits and credits: USD 1,400 each.

### Controls
- Receipt quantity cannot exceed the shipment item quantity.
- Vessel sale must reject missing or mismatched shipment_item_id.
- Vessel sale cannot consume more than the remaining quantity of that shipment item.
- Posting must atomically write vessel stock issue, sales-line COGS, balanced journal and audit log.
- A retry must not duplicate a sale.

## C. Cross-ledger reconciliation
- Warehouse inventory valuation plus vessel inventory valuation must reconcile to their designated inventory control accounts.
- The total cost assigned to all sales lines must reconcile to COGS debits.
- The sum of customer receivables must reconcile to the customer control account.
- Run each test at a fixed cutoff date and verify currency translation using the document's stored exchange rate.
