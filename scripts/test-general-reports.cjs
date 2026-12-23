const assert = require('node:assert/strict');
const fs = require('node:fs');

const html = fs.readFileSync('app/src/main/assets/index.html', 'utf8');
const start = html.indexOf('    function generalConvertAmount');
const end = html.indexOf('    function viewStatementsAndJournal()', start);
assert(start >= 0 && end > start, 'general report helpers must exist in the app');
const source = html.slice(start, end);

const state = {
  accounts: [
    { id: 'root', code: '6', name: 'المصاريف', opening: 0, nature: 'مدين', category: 'المصاريف التشغيلية' },
    { id: 'acc_exp_wages', parentId: 'root', code: '601', name: 'الأجور', opening: 0, nature: 'مدين', category: 'المصاريف التشغيلية' },
    { id: 'cash', code: '101', name: 'صندوق الليرة', opening: 0, currency: 'SYP', nature: 'مدين' },
    { id: 'rev', code: '401', name: 'المبيعات', opening: 0, nature: 'دائن' },
    { id: 'expense', parentId: 'root', code: '602', name: 'مصاريف أخرى', opening: 0, nature: 'مدين', category: 'المصاريف التشغيلية' },
    { id: 'child', parentId: 'expense', code: '6021', name: 'فرع فرعي', opening: 0, nature: 'مدين', category: 'المصاريف التشغيلية' },
    { id: 'acc_inv_cold', parentId: 'root', code: '104', name: 'تبريد مخزني', opening: 0, nature: 'مدين', category: 'الأصول المتداولة' },
    { id: 'acc_cogs_live', parentId: 'root', code: '501', name: 'تكلفة المواد الحية', opening: 0, nature: 'مدين', category: 'تكلفة المبيعات' },
    { id: 'openingChild', parentId: 'root', code: '603', name: 'رصيد افتتاحي', opening: 30000, openingCurrency: 'SYP', openingExchangeRate: 15000, nature: 'مدين', category: 'المصاريف التشغيلية' },
    { id: 'unknownOpening', parentId: 'root', code: '604', name: 'افتتاحي بلا سعر', opening: 100, openingCurrency: 'SYP', openingExchangeRate: 0, nature: 'مدين', category: 'المصاريف التشغيلية' }
  ],
  customers: [{ id: 'c1', name: 'زبون', opening: 150000, openingCurrency: 'SYP', openingExchangeRate: 15000 }],
  suppliers: [{ id: 's1', name: 'مورد', opening: 0 }],
  salesInvoices: [{
    id: 'sale1', invNo: 'S1', customerId: 'c1', date: '2026-12-10',
    currency: 'USD', exchangeRate: 15000, paidAmount: 300000,
    paidCurrency: 'SYP', paidExchangeRate: 15000, payAccount: 'cash',
    lines: [{ qty: 1, price: 100 }]
  }],
  purchaseInvoices: [{
    id: 'purchase1', invNo: 'P1', supplierId: 's1', date: '2026-12-10',
    currency: 'USD', exchangeRate: 15000, paidAmount: 10,
    paidCurrency: 'USD', paidExchangeRate: 15000, payAccount: 'cash',
    targetAccountId: 'expense', lines: [{ qty: 1, price: 50 }]
  }],
  vouchers: [
    { id: 'receipt1', vchNo: 'R1', type: 'سند قبض من زبون', partyId: 'c1', accountId: 'cash', date: '2026-12-12', amount: 10, currency: 'USD', exchangeRate: 15000 },
    { id: 'expense1', vchNo: 'E1', type: 'سند مصروف / سلفة / أصل', partyId: 'child', accountId: 'cash', date: '2026-12-12', amount: 150000, currency: 'SYP', exchangeRate: 15000 },
    { id: 'vch_cold_tr1', vchNo: 'CL-1', type: 'سند مصروف / سلفة / أصل', partyId: 'acc_inv_cold', accountId: 'cash', date: '2026-12-13', amount: 2, currency: 'USD', exchangeRate: 15000 }
  ],
  batches: [
    { id: 'batch1', batchNo: 'B1', date: '2026-12-12', directExpenses: 5, directExpenseCurrency: 'USD', directExpenseExchangeRate: 15000, expensePayAccountId: 'cash' },
    { id: 'legacyLive', batchNo: 'B2', date: '2026-12-13', sourceType: 'live_purchase', testLiveCost: 50, buyCurrency: 'USD', buyExchangeRate: 15000 },
    { id: 'flexConversion', batchNo: 'B3', date: '2026-12-14', sourceType: 'flexible_conversion', testLiveCost: 10, buyCurrency: 'USD', buyExchangeRate: 15000 }
  ],
  coldExpenses: [{ id: 'cold1', date: '2026-12-12', amount: 2, currency: 'USD', exchangeRate: 15000, payAccountId: 'cash', warehouseId: 'wh1' }],
  currencyTransfers: [],
  transfers: [
    { id: 'tr1', date: '2026-12-13', coldStorageCost: 2, coldStorageCostSyp: 30000, transferCostCurrency: 'USD', transferCostExchangeRate: 15000 },
    { id: 'tr2', date: '2026-12-14', coldStorageCost: 2, coldStorageCostSyp: 30000, transferCostCurrency: 'USD', transferCostExchangeRate: 15000 }
  ]
};

const normalizeCurrency = c => c === 'USD' ? 'USD' : 'SYP';
const findAccount = id => state.accounts.find(a => a.id === id);
const findCustomer = id => state.customers.find(a => a.id === id);
const findSupplier = id => state.suppliers.find(a => a.id === id);
const accountDescendants = (id, seen = new Set()) => {
  state.accounts.filter(a => a.parentId === id && !seen.has(a.id)).forEach(a => {
    seen.add(a.id);
    accountDescendants(a.id, seen);
  });
  return seen;
};
const analyzeBatch = b => ({ liveCost: Number(b.testLiveCost||0) });
const warehouseList = () => [{ id: 'wh1', name: 'البراد' }];

const helpers = new Function(
  'state', 'normalizeCurrency', 'findAccount', 'findCustomer',
  'findSupplier', 'accountDescendants', 'analyzeBatch', 'warehouseList',
  source + '\nreturn {generalPartyRows,generalAccountTreeRows,generalExpenseRows};'
)(state, normalizeCurrency, findAccount, findCustomer, findSupplier, accountDescendants, analyzeBatch, warehouseList);

let rows = helpers.generalPartyRows('customers', '2026-12-01', '2026-12-31', 'USD');
assert.equal(rows[0].opening, 10, 'opening SYP balance must use its stored historical rate');
assert.equal(rows[0].periodInvoices, 100, 'USD invoice must remain USD');
assert.equal(rows[0].periodPayments, 30, 'SYP and USD payments must each use their own stored rates');
assert.equal(rows[0].close, 80, 'customer closing balance must reconcile');

rows = helpers.generalPartyRows('suppliers', '2026-12-01', '2026-12-31', 'USD');
assert.equal(rows[0].close, 40, 'supplier closing balance must reconcile');

state.salesInvoices[0].exchangeRate = 0;
rows = helpers.generalPartyRows('customers', '2026-12-01', '2026-12-31', 'SYP');
assert(rows[0].missing.length > 0, 'missing historical FX must be flagged, not guessed');
rows = helpers.generalPartyRows('customers', '2026-12-01', '2026-12-31', 'USD');
assert.equal(rows[0].missing.length, 0, 'USD source transactions shown in USD do not require a conversion rate');

const accountRows = helpers.generalAccountTreeRows('root', '2026-12-01', '2026-12-31', 'USD');
assert(accountRows.some(r => r.id === 'expense' && r.close === 60), 'parent branch must aggregate nested child postings');
assert(accountRows.some(r => r.id === 'acc_exp_wages'), 'all direct children of selected parent must be listed');
assert.equal(accountRows.find(r => r.id === 'openingChild').close, 2, 'account opening balance must use its historical exchange rate');
assert(accountRows.find(r => r.id === 'unknownOpening').missing.length > 0, 'missing opening FX must not be silently converted');
const sypAccountRows = helpers.generalAccountTreeRows('root', '2026-12-01', '2026-12-31', 'SYP', {
  accBal: { acc_exp_wages: 75000, expense: 750000, child: 150000, openingChild: 30000, unknownOpening: 100 },
  accDebit: { acc_exp_wages: 75000, expense: 750000, child: 150000, openingChild: 0, unknownOpening: 0 },
  accCredit: {}
});
assert.equal(sypAccountRows.find(r => r.id === 'expense').close, 900000, 'SYP account-tree balance must use the posted ledger balance');
assert.equal(sypAccountRows.find(r => r.id === 'unknownOpening').missing.length, 0, 'SYP opening balances do not need an FX rate when shown in SYP');
const liveCostRows=helpers.generalAccountTreeRows('root','2026-12-01','2026-12-31','USD');
assert.equal(liveCostRows.find(r=>r.id==='acc_cogs_live').close,50,'legacy live-batch cost must appear in USD at its saved purchase rate and flexible conversion must not be double-counted');

const expenseRows = helpers.generalExpenseRows('2026-12-01', '2026-12-31', 'USD', 'root');
assert(expenseRows.some(r => r.label === 'E1' && r.amount === 10), 'expense voucher must be converted at its own historical rate');
assert(expenseRows.some(r => r.kind === 'ذبح وتقطيع' && r.amount === 5), 'slaughter expenses must appear in the general expense report');
const transferCoolingRows=expenseRows.filter(r=>r.kind==='تكلفة تبريد مخزنية');
assert.equal(transferCoolingRows.length,2,'transfer cooling must appear once when its voucher exists and once for legacy records without a voucher');
assert(transferCoolingRows.every(r=>r.amount===2),'transfer cooling must convert with the saved transfer FX rate');

console.log('Passed general reports tests: customer/supplier balances, historical FX, account-tree aggregation and expenses.');
