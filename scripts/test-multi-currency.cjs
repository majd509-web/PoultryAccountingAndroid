const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync('app/src/main/assets/index.html', 'utf8');
const start = html.indexOf('    function calcLedgerAndReports(');
const end = html.indexOf('\n    function buildJournal', start);
assert(start >= 0 && end > start, 'ledger function boundaries must exist');
const source = html.slice(start, end);
const accounts = [
  { id: 'acc_cash', opening: 1000000, currency: 'SYP', openingCurrency: 'SYP', nature: 'مدين', category: 'الأصول المتداولة' },
  { id: 'acc_cash_usd', opening: 100, currency: 'USD', openingCurrency: 'USD', nature: 'مدين', category: 'الأصول المتداولة' },
  { id: 'acc_opening_fx_test', opening: 30000, currency: 'USD', openingCurrency: 'SYP', openingExchangeRate: 15000, nature: 'مدين', category: 'الأصول المتداولة' },
  { id: 'acc_bank', opening: 0, nature: 'مدين', category: 'الأصول المتداولة' },
  { id: 'acc_rev_sales', opening: 0, nature: 'دائن', category: 'الإيرادات' },
  { id: 'acc_inv_raw', opening: 0, nature: 'مدين', category: 'الأصول المتداولة' },
  { id: 'acc_cogs_live', opening: 0, nature: 'مدين', category: 'تكلفة المبيعات' },
  { id: 'acc_exp_wages', opening: 0, nature: 'مدين', category: 'المصاريف التشغيلية' },
  { id: 'acc_inv_cold', opening: 0, nature: 'مدين', category: 'الأصول المتداولة' },
  { id: 'acc_cogs_cold', opening: 0, nature: 'مدين', category: 'تكلفة المبيعات' }
];
const state = {
  accounts, customers: [{ id: 'c1', opening: 0 }, { id: 'c_opening_fx', opening: 2, openingCurrency: 'USD', openingExchangeRate: 15000 }], suppliers: [{ id: 's1', opening: 0 }, { id: 's_opening_fx', opening: 3, openingCurrency: 'USD', openingExchangeRate: 15000 }],
  batches: [], salesInvoices: [], purchaseInvoices: [], vouchers: [],
  currencyTransfers: [], transfers: [], coldExpenses: [], adjustments: [], items: []
};
const amountToSyp = (amount, currency='SYP', rate=1) => {
  const n = Number(amount || 0);
  if (currency === 'USD' && !(Number(rate) > 0)) return null;
  return currency === 'USD' ? n * Number(rate) : n;
};
const normalizeCurrency = currency => currency === 'USD' ? 'USD' : 'SYP';
const historicalAmountToSyp = (amount, currency, rate) => {
  const n = Number(amount || 0);
  if (normalizeCurrency(currency) === 'SYP') return n;
  return Number(rate) > 0 ? n * Number(rate) : null;
};
const historicalAmountFromSyp = (amountSyp, currency, rate) => {
  const n = Number(amountSyp || 0);
  if (normalizeCurrency(currency) === 'SYP') return n;
  return Number(rate) > 0 ? n / Number(rate) : null;
};
const historicalConvert = (amount, fromCurrency, fromRate, toCurrency, toRate) => {
  if (normalizeCurrency(fromCurrency) === normalizeCurrency(toCurrency)) return Number(amount || 0);
  const base = historicalAmountToSyp(amount, fromCurrency, fromRate);
  return base === null ? null : historicalAmountFromSyp(base, toCurrency, toRate);
};
const context = {
  state,
  normalizeCurrency,
  historicalAmountToSyp,
  historicalAmountFromSyp,
  historicalConvert,
  findAccount: id => accounts.find(a => a.id === id),
  findItem: () => null,
  findCustomer: id => state.customers.find(c => c.id === id),
  findSupplier: id => state.suppliers.find(s => s.id === id),
  analyzeBatch: b => ({ liveCost: Number(b.testLiveCost||0) }),
  calcWarehouse: () => [],
  inPeriod: (date, from, to) => (!from || date >= from) && (!to || date <= to),
  amountToSyp
};
const report = vm.runInNewContext(source + '\ncalcLedgerAndReports', context);

// USD invoice, SYP receipt: the receivable is settled using the receipt's own FX,
// while the actual SYP cashbox receives the SYP amount (not the USD invoice amount).
state.salesInvoices.push({
  id: 'sale-1', date: '2026-12-01', customerId: 'c1', paymentType: 'آجل (ذمم)',
  currency: 'USD', exchangeRate: 15000, paidAmount: 1500000,
  paidCurrency: 'SYP', paidExchangeRate: 15000, payAccount: 'acc_cash',
  lines: [{ qty: 1, price: 100 }]
});
let result = report('2026-12-01', '2026-12-31');
assert.equal(result.accBal.acc_cash, 2500000);
assert.equal(result.accBal.acc_cash_usd, 100);
assert.equal(result.cusMap.c1.closeBal, 0);
assert.equal(result.accCredit.acc_rev_sales, 1500000);
assert.equal(result.fxWarnings.length, 0);
assert.equal(result.accBal.acc_opening_fx_test, 2,
  'account opening SYP must convert to USD using its saved opening rate');
assert.equal(result.cusMap.c_opening_fx.closeBal, 30000,
  'customer USD opening balance must convert to SYP using its saved opening rate');
assert.equal(result.supMap.s_opening_fx.closeBal, 45000,
  'supplier USD opening balance must convert to SYP using its saved opening rate');

// SYP invoice, USD receipt: USD cash increases in USD; the remaining debt is
// computed in SYP using the historical rate attached to the receipt.
state.salesInvoices = [{
  id: 'sale-2', date: '2026-12-02', customerId: 'c1', paymentType: 'آجل (ذمم)',
  currency: 'SYP', exchangeRate: 15000, paidAmount: 40,
  paidCurrency: 'USD', paidExchangeRate: 15000, payAccount: 'acc_cash_usd',
  lines: [{ qty: 1, price: 900000 }]
}];
result = report('2026-12-01', '2026-12-31');
assert.equal(result.accBal.acc_cash_usd, 140);
assert.equal(result.cusMap.c1.closeBal, 300000);

// USD supplier invoice paid partly in SYP: cash decreases in SYP and supplier
// payable remains the difference in SYP-equivalent terms.
state.salesInvoices = [];
state.purchaseInvoices = [{
  id: 'pur-1', date: '2026-12-03', supplierId: 's1', paymentType: 'آجل (ذمم)',
  currency: 'USD', exchangeRate: 15000, paidAmount: 300000,
  paidCurrency: 'SYP', paidExchangeRate: 15000, payAccount: 'acc_cash',
  targetAccountId: 'acc_inv_raw', lines: [{ itemId: 'itm_x', qty: 1, price: 100 }]
}];
result = report('2026-12-01', '2026-12-31');
assert.equal(result.accBal.acc_cash, 700000);
assert.equal(result.supMap.s1.closeBal, 1200000);
assert.equal(result.accDebit.acc_inv_raw, 1500000);

state.salesInvoices = [{
  id: 'legacy-usd', date: '2026-12-04', customerId: 'c1', paymentType: 'آجل (ذمم)',
  currency: 'USD', paidAmount: 0, paidCurrency: 'USD',
  lines: [{ qty: 1, price: 25 }]
}];
state.purchaseInvoices = [];
result = report('2026-12-01', '2026-12-31');
assert.ok(result.fxWarnings.some(w => w.kind === 'فاتورة مبيع' && w.id === 'legacy-usd'),
  'legacy USD invoice without historical FX must be flagged');
assert.equal(result.accCredit.acc_rev_sales, 0,
  'legacy USD invoice without FX must not be silently converted at 1:1');

// Slaughter and cooling costs are paid in their cashbox currency, while
// expense/inventory costing is kept in the SYP base currency.
state.salesInvoices = [];
state.batches = [{
  id: 'batch-usd-expense', batchNo: 'B-USD', date: '2026-12-05',
  sourceType: 'regular', directExpenses: 15, directExpenseCurrency: 'USD',
  directExpenseExchangeRate: 15000, directExpensesSyp: 225000,
  expensePayAccountId: 'acc_cash_usd'
}];
state.coldExpenses = [{
  id: 'cold-usd', date: '2026-12-05', amount: 10, currency: 'USD',
  exchangeRate: 15000, amountSyp: 150000, payAccountId: 'acc_cash_usd'
}];
result = report('2026-12-01', '2026-12-31');
assert.equal(result.accBal.acc_cash_usd, 75,
  'USD cashbox must be reduced by slaughter and cooling amounts exactly once');
assert.equal(result.accDebit.acc_exp_wages, 225000,
  'slaughter expense must be posted once in SYP base currency');
assert.equal(result.accDebit.acc_inv_cold, 150000,
  'cooling asset movement must be posted in SYP base currency');
assert.equal(result.periodExpenses, 225000,
  'slaughter wages must not be double-counted in net expenses');
state.batches.push({
  id: 'batch-old-usd-expense', batchNo: 'B-OLD', date: '2026-11-05',
  sourceType: 'regular', directExpenses: 5, directExpenseCurrency: 'USD',
  directExpenseExchangeRate: 15000, directExpensesSyp: 75000,
  expensePayAccountId: 'acc_cash_usd'
});
result = report('2026-12-01', '2026-12-31');
assert.equal(result.accBal.acc_cash_usd, 70,
  'historical slaughter expenses before the selected period must still reduce the closing cashbox balance');
assert.equal(result.accDebit.acc_exp_wages, 225000,
  'historical slaughter expenses must not enter the selected period expense movement');


state.salesInvoices=[];state.purchaseInvoices=[];state.coldExpenses=[];state.batches=[{id:'legacy-live',date:'2026-12-06',sourceType:'legacy_live',testLiveCost:50,buyCurrency:'USD',buyExchangeRate:15000}];
result=report('2026-12-01','2026-12-31');
assert.equal(result.accBal.acc_cogs_live,750000,'legacy live-batch COGS must convert USD to base SYP at the saved purchase rate');
state.batches=[{id:'internal-conversion',date:'2026-12-07',sourceType:'flexible_conversion',testLiveCost:50,buyCurrency:'USD',buyExchangeRate:15000}];
result=report('2026-12-01','2026-12-31');
assert.equal(result.accBal.acc_cogs_live,0,'internal stock conversion must not be double-counted as COGS');

console.log('Passed multi-currency invoice/payment ledger, legacy FX, slaughter and cooling expense tests.');
