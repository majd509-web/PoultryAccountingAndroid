const assert = require('node:assert/strict');
const fs = require('node:fs');
const html = fs.readFileSync('app/src/main/assets/index.html', 'utf8');
const start = html.indexOf('    function calcWarehouse(');
const end = html.indexOf('    function ', start + 15);
assert(start >= 0 && end > start, 'calcWarehouse must exist');
const state = {
  items: [
    { id: 'raw', openingQty: 10, openingCost: 15000, openingCostCurrency: 'SYP', openingCostExchangeRate: 15000 },
    { id: 'purchased', openingQty: 0, openingCost: 0 },
    { id: 'cut', openingQty: 0, openingCost: 0 },
    { id: 'legacyCut', openingQty: 0, openingCost: 0 },
    { id: 'unknown', openingQty: 4, openingCost: 100, openingCostCurrency: 'SYP', openingCostExchangeRate: 0 }
  ],
  batches: [{ id: 'flex1', date: '2026-12-10', sourceType: 'flexible_conversion',
    inputMaterial: { itemId: 'raw', warehouseId: 'wh_main', qty: 10, unitCost: 15000, usdUnitCost: 1 }, outputs: [] },
    { id: 'legacyLive', date: '2026-12-11', sourceType: 'live_purchase', liveWeight: 10, buyPricePerKg: 5, buyCurrency: 'USD', buyExchangeRate: 15000 }],
  purchaseInvoices: [{ id: 'purchase1', date: '2026-12-11', currency: 'USD', exchangeRate: 15000,
    lines: [{ itemId: 'purchased', qty: 2, price: 5, warehouseId: 'wh_main' }] }],
  salesInvoices: [], adjustments: [], transfers: [{ id: 'tr1', date: '2026-12-12', fromWarehouseId: 'wh_main', toWarehouseId: 'wh2', coldStorageCost: 2, transferCostCurrency: 'USD', transferCostExchangeRate: 15000, lines: [{ itemId: 'purchased', qty: 1 }] }], coldExpenses: []
};
const findItem = id => state.items.find(x => x.id === id);
const warehouseList = () => [{ id: 'wh_main', name: 'الرئيسي' }, { id: 'wh2', name: 'البراد' }];
const analyzeBatch = b => b.inputMaterial
  ? { totalCutsKg: 10, cutRows: [{ itemId: 'cut', warehouseId: 'wh_main', weight: 10, rev: 100 }] }
  : b.id === 'legacyLive'
    ? { totalCutsKg: 10, totalExpectedRev: 100, cutRows: [{ itemId: 'legacyCut', warehouseId: 'wh_main', weight: 10, rev: 100 }] }
    : { totalCutsKg: 0, cutRows: [] };
const normalizeCurrency = c => c === 'USD' ? 'USD' : 'SYP';
const historicalAmountToSyp = (amount, currency, rate) => normalizeCurrency(currency) === 'SYP' ? Number(amount || 0) : Number(rate) > 0 ? Number(amount || 0) * Number(rate) : null;
const historicalAmountFromSyp = (amount, currency, rate) => normalizeCurrency(currency) === 'SYP' ? Number(amount || 0) : Number(rate) > 0 ? Number(amount || 0) / Number(rate) : null;
const historicalConvert = (amount, fromCurrency, fromRate, toCurrency, toRate) => {
  if (normalizeCurrency(fromCurrency) === normalizeCurrency(toCurrency)) return Number(amount || 0);
  const syp = historicalAmountToSyp(amount, fromCurrency, fromRate);
  return syp === null ? null : historicalAmountFromSyp(syp, toCurrency, toRate);
};
const inPeriod = (date, from, to) => (!from || date >= from) && (!to || date <= to);
const calcWarehouse = new Function('state','warehouseList','analyzeBatch','historicalAmountToSyp','historicalConvert','findItem','inPeriod',
  html.slice(start, end) + '\nreturn calcWarehouse;')(state,warehouseList,analyzeBatch,historicalAmountToSyp,historicalConvert,findItem,inPeriod);
const rows = calcWarehouse('', '', '');
const raw = rows.find(x => x.id === 'raw');
const purchased = rows.find(x => x.id === 'purchased');
const cut = rows.find(x => x.id === 'cut');
const unknown = rows.find(x => x.id === 'unknown');
const legacyCut = rows.find(x => x.id === 'legacyCut');
assert.equal(raw.closeQty, 0, 'raw stock must be consumed');
assert.equal(cut.closeQty, 10, 'converted output quantity must be stocked');
assert.equal(cut.usdValue, 10, 'converted output must carry USD cost layer');
assert.equal(cut.usdUnitCost, 1, 'converted output USD unit cost must preserve historical raw cost');
assert.equal(purchased.usdValue, 10, 'USD purchase must retain invoice-currency cost');
assert.equal(purchased.stockValue, 150000, 'USD purchase must retain SYP base cost at invoice rate');
assert.equal(purchased.coldStockValue, 30000, 'USD transfer cooling must be capitalized in SYP using its saved rate');
assert.equal(legacyCut.usdValue, 50, 'legacy live-batch outputs must preserve the original USD cost layer');
assert.equal(legacyCut.stockValue, 750000, 'legacy live-batch outputs must convert to base SYP at the saved rate');
assert.equal(unknown.unknownUsdQty, 4, 'stock without historical FX must be flagged');
assert.equal(unknown.usdUnitCost, null, 'unknown historical FX must not be invented');
console.log('Stock USD historical-cost tests passed (11 assertions).');
