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
    findItem: id => state.items.find(item => item.id === id),
    historicalAmountToSyp: (amount, currency, rate) => currency === 'USD' ? (Number(rate) > 0 ? Number(amount || 0) * Number(rate) : null) : Number(amount || 0),
    historicalConvert: (amount, fromCurrency, fromRate, toCurrency, toRate) => {
      if ((fromCurrency || 'SYP') === (toCurrency || 'SYP')) return Number(amount || 0);
      if (fromCurrency === 'USD' && Number(fromRate) > 0 && toCurrency !== 'USD') return Number(amount || 0) * Number(fromRate);
      if (fromCurrency !== 'USD' && toCurrency === 'USD' && Number(toRate) > 0) return Number(amount || 0) / Number(toRate);
      return null;
    }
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
  assert.equal(x.stockValue, 2000, 'cooling allocation must remain excluded from base inventory value');
  assert.equal(x.unitCost, 10, 'base unit cost must not absorb cooling expenses');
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
  assert(html.includes("applyAcc('acc_inv_cold',amountSyp,e.date)"), 'cooling cost must initially be capitalized in the base currency');
  assert(html.includes("const cogs = openInvVal + periodPurchases + periodBatchRaw + periodColdReleased - closeInvVal;"), 'COGS must include only cooling cost released from stock');
}
// Report integration: the cash payment is booked once and only released cooling enters COGS.
{
  const reportStart = html.indexOf('    function calcLedgerAndReports(');
  const reportEnd = html.indexOf('\n    function buildJournal', reportStart);
  assert(reportStart >= 0 && reportEnd > reportStart, 'report function boundaries must exist');
  const reportSource = html.slice(reportStart, reportEnd);
  const accounts = [
    { id: 'acc_cash', opening: 1000, nature: 'مدين', category: 'الأصول المتداولة' },
    { id: 'acc_bank', opening: 500, nature: 'مدين', category: 'الأصول المتداولة' },
    { id: 'acc_inv_cold', opening: 0, nature: 'مدين', category: 'الأصول المتداولة' },
    { id: 'acc_cogs_cold', opening: 0, nature: 'مدين', category: 'تكلفة المبيعات' },
    { id: 'acc_rev_sales', opening: 0, nature: 'دائن', category: 'الإيرادات' }
  ];
  const state = {
    accounts, customers: [], suppliers: [], batches: [], salesInvoices: [],
    purchaseInvoices: [], vouchers: [], transfers: [],
    coldExpenses: [{ date: '2026-01-02', amount: 100, warehouseId: 'wh1', payAccountId: 'acc_cash' }]
  };
  let closeCold = 100;
  const context = {
    state,
    normalizeCurrency: c => c === 'USD' ? 'USD' : 'SYP',
    historicalAmountToSyp: (amount, currency, rate) => currency === 'USD' ? (Number(rate) > 0 ? Number(amount || 0) * Number(rate) : null) : Number(amount || 0),
    historicalConvert: (amount, fromCurrency, fromRate, toCurrency, toRate) => {
      if ((fromCurrency || 'SYP') === (toCurrency || 'SYP')) return Number(amount || 0);
      if (fromCurrency === 'USD' && Number(fromRate) > 0 && toCurrency !== 'USD') return Number(amount || 0) * Number(fromRate);
      if (fromCurrency !== 'USD' && toCurrency === 'USD' && Number(toRate) > 0) return Number(amount || 0) / Number(toRate);
      return null;
    },
    findAccount: id => accounts.find(account => account.id === id),
    warnFx: () => {},
    inPeriod: () => true,
    analyzeBatch: () => ({}),
    findItem: () => null,
    calcWarehouse: () => [{ openColdValue: 0, coldStockValue: closeCold, openValue: 0, stockValue: 0 }]
  };
  const report = vm.runInNewContext(reportSource + '\ncalcLedgerAndReports', context);
  let result = report('2026-01-01', '2026-01-31');
  assert.equal(result.cashBal, 900);
  assert.equal(result.accBal.acc_inv_cold, 100);
  assert.equal(result.accDebit.acc_cogs_cold, 0);
  assert.equal(result.cogs, 0);
  closeCold = 50;
  result = report('2026-01-01', '2026-01-31');
  assert.equal(result.cashBal, 900);
  assert.equal(result.accBal.acc_inv_cold, 50);
  assert.equal(result.accDebit.acc_cogs_cold, 50);
  assert.equal(result.cogs, 50);
}
// Slaughter/cutting batch expenses must reduce cash once while remaining in batch costing.
{
  const reportStart = html.indexOf('    function calcLedgerAndReports(');
  const reportEnd = html.indexOf('\n    function buildJournal', reportStart);
  const reportSource = html.slice(reportStart, reportEnd);
  const accounts = [
    { id: 'acc_cash', opening: 1000, nature: 'مدين', category: 'الأصول المتداولة' },
    { id: 'acc_bank', opening: 0, nature: 'مدين', category: 'الأصول المتداولة' },
    { id: 'acc_cogs_live', opening: 0, nature: 'مدين', category: 'تكلفة المبيعات' },
    { id: 'acc_exp_wages', opening: 0, nature: 'مدين', category: 'المصاريف التشغيلية' },
    { id: 'acc_rev_sales', opening: 0, nature: 'دائن', category: 'الإيرادات' }
  ];
  const state = {
    accounts, customers: [], suppliers: [],
    batches: [{ id: 'batch-cash-test', date: '2026-01-02', directExpenses: 125 }],
    salesInvoices: [], purchaseInvoices: [], vouchers: [], transfers: [], coldExpenses: []
  };
  const context = {
    state,
    normalizeCurrency: c => c === 'USD' ? 'USD' : 'SYP',
    historicalAmountToSyp: (amount, currency, rate) => currency === 'USD' ? (Number(rate) > 0 ? Number(amount || 0) * Number(rate) : null) : Number(amount || 0),
    historicalConvert: (amount, fromCurrency, fromRate, toCurrency, toRate) => {
      if ((fromCurrency || 'SYP') === (toCurrency || 'SYP')) return Number(amount || 0);
      if (fromCurrency === 'USD' && Number(fromRate) > 0 && toCurrency !== 'USD') return Number(amount || 0) * Number(fromRate);
      if (fromCurrency !== 'USD' && toCurrency === 'USD' && Number(toRate) > 0) return Number(amount || 0) / Number(toRate);
      return null;
    },
    warnFx: () => {},
    findAccount: id => accounts.find(account => account.id === id),
    inPeriod: () => true,
    analyzeBatch: () => ({ liveCost: 0, totalCost: 125 }),
    findItem: () => null,
    calcWarehouse: () => [{ openColdValue: 0, coldStockValue: 0, openValue: 0, stockValue: 0 }]
  };
  const report = vm.runInNewContext(reportSource + '\ncalcLedgerAndReports', context);
  const result = report('2026-01-01', '2026-01-31');
  assert.equal(result.cashBal, 875, 'batch expenses must reduce cash by exactly the expense amount');
  assert.equal(result.accDebit.acc_exp_wages, 125, 'legacy slaughter expense posting must remain intact');
}
// Flexible conversion expenses must be charged to cash and the independent
// slaughter/cutting expense account, not added to purchases/COGS or inventory.
{
  const reportStart = html.indexOf('    function calcLedgerAndReports(');
  const reportEnd = html.indexOf('\n    function buildJournal', reportStart);
  const reportSource = html.slice(reportStart, reportEnd);
  const accounts = [
    { id: 'acc_cash', opening: 1000, nature: 'مدين', category: 'الأصول المتداولة' },
    { id: 'acc_bank', opening: 0, nature: 'مدين', category: 'الأصول المتداولة' },
    { id: 'acc_cogs_live', opening: 0, nature: 'مدين', category: 'تكلفة المبيعات' },
    { id: 'acc_exp_wages', opening: 0, nature: 'مدين', category: 'المصاريف التشغيلية' },
    { id: 'acc_rev_sales', opening: 0, nature: 'دائن', category: 'الإيرادات' }
  ];
  const state = {
    accounts, customers: [], suppliers: [],
    batches: [{ id: 'flex-expense-test', date: '2026-01-02', sourceType: 'flexible_conversion',
      inputMaterial: { itemId: 'A', warehouseId: 'wh1', qty: 100, unitCost: 10 },
      outputs: [{ itemId: 'B', warehouseId: 'wh1', qty: 100 }],
      directExpenses: 125, directExpensesSyp: 125, directExpenseCurrency: 'SYP',
      directExpenseExchangeRate: 1, expensePayAccountId: 'acc_cash' }],
    salesInvoices: [], purchaseInvoices: [], vouchers: [], transfers: [], coldExpenses: []
  };
  const context = {
    state,
    normalizeCurrency: c => c === 'USD' ? 'USD' : 'SYP',
    historicalAmountToSyp: (amount, currency, rate) => currency === 'USD' ? (Number(rate) > 0 ? Number(amount || 0) * Number(rate) : null) : Number(amount || 0),
    historicalConvert: (amount, fromCurrency, fromRate, toCurrency, toRate) => {
      if ((fromCurrency || 'SYP') === (toCurrency || 'SYP')) return Number(amount || 0);
      if (fromCurrency === 'USD' && Number(fromRate) > 0 && toCurrency !== 'USD') return Number(amount || 0) * Number(fromRate);
      if (fromCurrency !== 'USD' && toCurrency === 'USD' && Number(toRate) > 0) return Number(amount || 0) / Number(toRate);
      return null;
    },
    warnFx: () => {},
    findAccount: id => accounts.find(account => account.id === id),
    inPeriod: () => true,
    analyzeBatch: () => ({ liveCost: 1000, totalCost: 1125 }),
    findItem: () => null,
    calcWarehouse: () => [{ openColdValue: 0, coldStockValue: 0, openValue: 0, stockValue: 0 }]
  };
  const report = vm.runInNewContext(reportSource + '\ncalcLedgerAndReports', context);
  const result = report('2026-01-01', '2026-01-31');
  assert.equal(result.cashBal, 875, 'flexible-conversion expense must reduce cash once');
  assert.equal(result.accDebit.acc_exp_wages, 125, 'flexible-conversion expense must post to its independent expense account');
  assert.equal(result.periodBatchRaw, 0, 'conversion expense must not be added to raw-material purchases/COGS');
  assert.equal(result.cogs, 0, 'conversion expense must not inflate inventory COGS');
  assert.equal(result.periodExpenses, 125, 'conversion expense must reduce net profit as an operating expense');
  assert.equal(result.netProfit, -125, 'net profit must reflect the expense exactly once');
}

console.log('Passed warehouse costing, cooling allocation, and batch-expense regression checks.');
