const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync('app/src/main/assets/index.html', 'utf8');
const start = html.indexOf('    function calcWarehouse(');
const end = html.indexOf('\\n    function calcLedgerAndReports', start);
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
  return vm.runInNewContext(source + '\\ncalcWarehouse', context);
}
function row(state, warehouseId) {
  return calculate(state)('', '', warehouseId).find(item => item.id === 'A');
}

// 100 kg + 100 cooling cost, then another 100 kg: remaining cooling is 0.5 per kg.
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

// Cooling cost remains pending in an empty warehouse and attaches to later stock.
{
  const s = makeState();
  s.coldExpenses = [{ date: '2026-01-01', warehouseId: 'wh1', amount: 100 }];
  s.purchaseInvoices = [{ date: '2026-01-02', warehouseId: 'wh1', lines: [{ itemId: 'A', qty: 100, price: 10, warehouseId: 'wh1' }] }];
  const x = row(s, 'wh1');
  assert.equal(x.closeQty, 100);
  assert.equal(x.coldStockValue, 100);
}

// Previously sold stock keeps its cooling share when new stock arrives later.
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
  assert.equal(x.coldStockValue, 50); // 50 was released with the historical sale.
}

// Cooling cost follows the transferred stock to another warehouse.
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

console.log('Passed 4 warehouse cooling-cost regression tests.');
