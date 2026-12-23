const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync('app/src/main/assets/index.html', 'utf8');
const helperStart = html.indexOf('    const CURRENCY_CODES');
const helperEnd = html.indexOf('\n    function findAccount', helperStart);
assert(helperStart >= 0 && helperEnd > helperStart, 'currency helpers must exist');
const helperSource = html.slice(helperStart, helperEnd);
const helperContext = { state: { accounts: [
  { id: 'acc_cash', name: 'SYP cash', currency: 'SYP' },
  { id: 'acc_cash_usd', name: 'USD cash', currency: 'USD' }
]}, esc: x => String(x) };
vm.runInNewContext(helperSource, helperContext);
const toSyp = vm.runInNewContext('amountToSyp', helperContext);
const fromSyp = vm.runInNewContext('amountFromSyp', helperContext);
const convert = vm.runInNewContext('convertCurrencyAmount', helperContext);
assert.equal(toSyp(100, 'USD', 10000), 1000000);
assert.equal(toSyp(1000000, 'SYP', 10000), 1000000);
assert.equal(fromSyp(1000000, 'USD', 10000), 100);
assert.equal(convert(1000000, 'SYP', 'USD', 10000), 100);
assert.equal(convert(100, 'USD', 'SYP', 10000), 1000000);
assert.equal(fromSyp(1000000, 'USD', 0), null, 'unknown historical FX must not silently become 1:1');
const options = vm.runInNewContext('cashAccountOptions', helperContext);
assert(options('USD').includes('acc_cash_usd'));
assert(!options('USD').includes('acc_cash"'));

const ledgerStart = html.indexOf('    function calcLedgerAndReports(');
const ledgerEnd = html.indexOf('\n    function buildJournal', ledgerStart);
assert(ledgerStart >= 0 && ledgerEnd > ledgerStart, 'ledger function must exist');
const ledgerSource = html.slice(ledgerStart, ledgerEnd);
const accounts = [
  { id:'acc_cash', opening:1000000, nature:'مدين', category:'الأصول المتداولة', currency:'SYP' },
  { id:'acc_cash_usd', opening:0, nature:'مدين', category:'الأصول المتداولة', currency:'USD' },
  { id:'acc_rev_sales', opening:0, nature:'دائن', category:'الإيرادات' },
  { id:'acc_inv_raw', opening:0, nature:'مدين', category:'الأصول المتداولة' },
  { id:'acc_cogs_live', opening:0, nature:'مدين', category:'تكلفة المبيعات' }
];
const state = {
  accounts,
  customers:[{id:'c1',opening:0}],
  suppliers:[{id:'s1',opening:0}],
  batches:[],
  salesInvoices:[{id:'sale1',date:'2026-01-02',customerId:'c1',paymentType:'آجل (ذمم)',currency:'USD',exchangeRate:10000,paidCurrency:'USD',paidExchangeRate:10000,paidAmount:40,payAccount:'acc_cash_usd',lines:[{qty:1,price:100}]}],
  purchaseInvoices:[{id:'pur1',date:'2026-01-03',supplierId:'s1',paymentType:'آجل (ذمم)',currency:'USD',exchangeRate:10000,paidCurrency:'USD',paidExchangeRate:10000,paidAmount:50,payAccount:'acc_cash_usd',targetAccountId:'acc_inv_raw',lines:[{itemId:'item1',qty:1,price:200}]}],
  vouchers:[{id:'v1',date:'2026-01-04',type:'سند قبض من زبون',partyId:'c1',accountId:'acc_cash_usd',amount:10,currency:'USD',exchangeRate:11000}],
  currencyTransfers:[{id:'fx1',date:'2026-01-05',fromAccountId:'acc_cash',toAccountId:'acc_cash_usd',sourceAmount:500000,targetAmount:50,fromCurrency:'SYP',toCurrency:'USD',exchangeRate:10000}],
  coldExpenses:[],transfers:[]
};
const context = {
  state,
  findAccount:id=>accounts.find(a=>a.id===id),
  findItem:()=>null,
  inPeriod:()=>true,
  analyzeBatch:()=>({liveCost:0,totalCost:0}),
  calcWarehouse:()=>[]
};
const ledger = vm.runInNewContext(ledgerSource+'\ncalcLedgerAndReports',context);
const result = ledger('2026-01-01','2026-01-31');
assert.equal(result.accBal.acc_rev_sales,1000000);
assert.equal(result.accBal.acc_inv_raw,2000000);
assert.equal(result.cusMap.c1.closeBal,490000, 'customer balance is SYP base: 100 USD invoice - 40 USD paid - 10 USD receipt at 11,000');
assert.equal(result.supMap.s1.closeBal,1500000);
assert.equal(result.cashUsdBal,50, 'USD cash remains in native USD');
assert.equal(result.cashBal,500000, 'SYP cash reflects the transfer');
console.log('Passed 16 SYP/USD conversion, ledger, cashbox and transfer checks.');
