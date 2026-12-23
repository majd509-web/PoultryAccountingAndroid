const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync('app/src/main/assets/index.html', 'utf8');
const start = html.indexOf('    function calcWarehouse(');
const end = html.indexOf('\n    function calcLedgerAndReports', start);
assert(start >= 0 && end > start, 'calcWarehouse function boundaries must exist');
const source = html.slice(start, end);
const inPeriod = (date, from, to) => (!from || date >= from) && (!to || date <= to);
const analyzeBatch = () => ({ cutRows: [], totalCutsKg: 0 });
const makeState = () => ({
  items: [{ id: 'A', openingQty: 0, openingCost: 0, wholesale: 10, minStock: 0 }],
  batches: [], purchaseInvoices: [], salesInvoices: [], adjustments: [],
  transfers: [], coldExpenses: [], warehouses: [{ id: 'wh1', name: 'مستودع عادي' }]
});
function calculate(state) {
  const context = {
    state,
    warehouseList: () => state.warehouses,
    analyzeBatch,
    inPeriod,
    findItem: id => state.items.find(item => item.id === id)
  };
  return vm.runInNewContext(source + '\ncalcWarehouse', context);
}
function row(state, warehouseId) {
  return calculate(state)('', '', warehouseId).find(item => item.id === 'A');
}
{
  const s = makeState();
  s.purchaseInvoices = [
    { date: '2026-01-01', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] },
    { date: '2026-01-03', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] }
  ];
  s.coldExpenses = [{ date: '2026-01-02', warehouseId: 'wh1', amount: 100 }];
  const x = row(s, 'wh1');
  assert.equal(x.closeQty, 200);
  assert.equal(x.coldStockValue / x.closeQty, 0.5);
}
{
  const s = makeState();
  s.coldExpenses = [{ date: '2026-01-01', warehouseId: 'wh1', amount: 100 }];
  s.purchaseInvoices = [{ date: '2026-01-02', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] }];
  const x = row(s, 'wh1');
  assert.equal(x.closeQty, 100);
  assert.equal(x.coldStockValue, 100);
}
{
  const s = makeState();
  s.purchaseInvoices = [
    { date: '2026-01-01', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] },
    { date: '2026-01-04', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] }
  ];
  s.coldExpenses = [{ date: '2026-01-02', warehouseId: 'wh1', amount: 100 }];
  s.salesInvoices = [{ date: '2026-01-03', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 50, price: 20, warehouseId: 'wh1' }] }];
  const x = row(s, 'wh1');
  assert.equal(x.closeQty, 150);
  assert.equal(x.coldStockValue, 50);
}
{
  const s = makeState();
  s.warehouses.push({ id: 'wh2', name: 'مستودع ثانٍ' });
  s.purchaseInvoices = [{ date: '2026-01-01', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] }];
  s.coldExpenses = [{ date: '2026-01-02', warehouseId: 'wh1', amount: 100 }];
  s.transfers = [{ date: '2026-01-03', fromWarehouseId: 'wh1', toWarehouseId: 'wh2', coldStorageCost: 0, lines: [{ itemId: 'A', qty: 50 }] }];
  const from = row(s, 'wh1');
  const to = row(s, 'wh2');
  assert.equal(from.closeQty, 50);
  assert.equal(to.closeQty, 50);
  assert.equal(from.coldStockValue, 50);
  assert.equal(to.coldStockValue, 50);
}
// The pool is shared across different SKUs in the same warehouse.
{
  const s = makeState();
  s.items.push({ id: 'B', openingQty: 0, openingCost: 0, wholesale: 20, minStock: 0 });
  s.purchaseInvoices = [
    { date: '2026-01-01', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] },
    { date: '2026-01-03', warehouseId: 'wh1', lines: [{ itemId: 'B', qty: 100, price: 20, warehouseId: 'wh1' }] }
  ];
  s.coldExpenses = [{ date: '2026-01-02', warehouseId: 'wh1', amount: 100 }];
  const rows = calculate(s)('', '', 'wh1');
  const a = rows.find(item => item.id === 'A');
  const b = rows.find(item => item.id === 'B');
  assert.equal(a.coldStockValue, 50);
  assert.equal(b.coldStockValue, 50);
}
// Existing opening stock remains the opening balance after the replay refactor.
{
  const s = makeState();
  s.items[0].openingQty = 20;
  s.items[0].openingCost = 5;
  const x = row(s, 'wh_main');
  assert.equal(x.openQty, 20);
  assert.equal(x.closeQty, 20);
  assert.equal(x.openValue, 100);
}
// Historical transfer cooling charges continue to move with the transferred stock.
{
  const s = makeState();
  s.warehouses.push({ id: 'wh2', name: 'مستودع ثانٍ' });
  s.purchaseInvoices = [{ date: '2026-01-01', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] }];
  s.transfers = [{ date: '2026-01-02', fromWarehouseId: 'wh1', toWarehouseId: 'wh2', coldStorageCost: 30, lines: [{ itemId: 'A', qty: 100 }] }];
  const x = row(s, 'wh2');
  assert.equal(x.closeQty, 100);
  assert.equal(x.coldStockValue, 30);
}
// Financial posting: pay once, capitalize cooling, and expense only the released share.
{
  assert(html.includes("applyAcc(e.payAccountId||'acc_cash',-amount,e.date)"), 'cooling payment must reduce the selected cash/bank account once');
  assert(html.includes("applyAcc('acc_inv_cold',amount,e.date)"), 'cooling cost must initially be capitalized');
  assert(html.includes("const cogs = openInvVal + periodPurchases + periodBatchRaw + periodColdReleased - closeInvVal;"), 'COGS must include only cooling cost released from stock');
}
console.log('Passed 8 warehouse cooling-cost regression checks.');
