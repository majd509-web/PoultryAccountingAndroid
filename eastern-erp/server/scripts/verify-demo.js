import "dotenv/config";
import pg from "pg";
const {Pool}=pg;
const pool=new Pool({connectionString:process.env.DATABASE_URL,ssl:process.env.PGSSLMODE==="require"?{rejectUnauthorized:true}:undefined});
try{
 const {rows:[sales]}=await pool.query("SELECT count(*)::int AS n FROM sales_documents WHERE status='POSTED'");
 if(sales.n!==2)throw new Error("Expected two posted demo sales, got "+sales.n);
 const {rows:[shipments]}=await pool.query("SELECT count(*)::int AS n FROM shipments WHERE shipment_no LIKE 'DEMO-%'");
 if(shipments.n<2)throw new Error("Demo shipments are missing");
 const {rows:[stock]}=await pool.query("SELECT round(sum(inventory_value_usd),2) AS v FROM eastern_stock_by_warehouse");
 if(Number(stock.v)!==4425)throw new Error("Warehouse inventory value mismatch: "+stock.v);
 const {rows:[packaged]}=await pool.query("SELECT round(sum(quantity_on_hand_base),4) AS q,round(sum(inventory_value_usd),2) AS v FROM eastern_stock_by_warehouse WHERE variant_code='DEMO-BAG-25'");
 if(Number(packaged.q)!==1||Number(packaged.v)!==1125)throw new Error("Demo packaged stock mismatch: "+JSON.stringify(packaged));
 const {rows:[bulk]}=await pool.query("SELECT round(sum(quantity_on_hand_base),4) AS q FROM eastern_stock_by_warehouse WHERE item_id=(SELECT id FROM items WHERE sku='OIL-001') AND variant_code='BULK'");
 if(Number(bulk.q)!==3)throw new Error("Demo bulk stock should remain 3 tonnes: "+JSON.stringify(bulk));
 const {rows:[vessel]}=await pool.query("SELECT round(sum(quantity_on_vessel),4) AS q,round(sum(value_on_vessel_usd),2) AS v FROM eastern_vessel_inventory_balance");
 if(Number(vessel.q)!==8 || Number(vessel.v)!==6880)throw new Error("Vessel stock valuation mismatch: "+JSON.stringify(vessel));
 const {rows:[balance]}=await pool.query("SELECT round(sum(debit_usd),2) AS d,round(sum(credit_usd),2) AS c FROM journal_lines jl JOIN journal_entries je ON je.id=jl.journal_entry_id WHERE je.status='POSTED'");
 if(Number(balance.d)!==Number(balance.c))throw new Error("Trial balance does not balance: "+JSON.stringify(balance));
 const {rows:[vouchers]}=await pool.query("SELECT count(*)::int AS n FROM cash_vouchers WHERE voucher_no IN ('DEMO-CV-REC-001','DEMO-CV-PAY-001') AND journal_entry_id IS NOT NULL");
 if(vouchers.n!==2)throw new Error("Demo receipt/payment vouchers are missing or unlinked");
 const {rows:[cash]}=await pool.query("SELECT count(*)::int AS n FROM cash_transfers WHERE transfer_no='DEMO-CASH-001' AND journal_entry_id IS NOT NULL");
 if(cash.n!==1)throw new Error("Cash transfer is not linked to its journal");
 console.log("PASS: demo import, landed cost, vessel sale, warehouse sale, stock transfer, packaging, expense, advance, FX transfer, receipt/payment vouchers and balanced GL");
}finally{await pool.end();}
