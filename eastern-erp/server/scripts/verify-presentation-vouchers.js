import "dotenv/config";
import pg from "pg";
const {Pool}=pg;
const pool=new Pool({connectionString:process.env.DATABASE_URL,ssl:process.env.PGSSLMODE==="require"?{rejectUnauthorized:true}:undefined});
const c=await pool.connect();
const tag=String(Date.now()).slice(-8);
const code=x=>"T"+tag+"-"+x;
try{
 await c.query("BEGIN");
 const account=async(codeVal,name,cls,side,group)=>(await c.query("INSERT INTO accounts(code,name_ar,level_no,account_class,normal_side,statement_group,is_postable) VALUES($1,$2,1,$3,$4,$5,true) RETURNING id",[code(codeVal),name,cls,side,group])).rows[0].id;
 const asset=await account("AST","أصل اختبار تغليف","ASSET","D","BALANCE");
 const expense=await account("EXP","مصروف اختبار","EXPENSE","D","PROFIT_LOSS");
 const user=(await c.query("INSERT INTO users(username,display_name_ar,password_hash) VALUES($1,'مستخدم اختبار','not-a-login-hash') RETURNING id",[code("USR")])).rows[0].id;
 const wh1=(await c.query("INSERT INTO warehouses(code,name_ar) VALUES($1,'مستودع دوكما اختبار') RETURNING id",[code("W1")])).rows[0].id;
 const wh2=(await c.query("INSERT INTO warehouses(code,name_ar) VALUES($1,'مستودع مكيس اختبار') RETURNING id",[code("W2")])).rows[0].id;
 const wh3=(await c.query("INSERT INTO warehouses(code,name_ar) VALUES($1,'مستودع مكيس 2 اختبار') RETURNING id",[code("W3")])).rows[0].id;
 const item=(await c.query("INSERT INTO items(sku,name_ar,base_unit_code,unit_family,inventory_account_id,cogs_account_id,revenue_account_id) VALUES($1,'مادة تغليف اختبار','TONNE','MASS',$2,$3,$3) RETURNING id",[code("ITEM"),asset,expense])).rows[0].id;
 const bulk=(await c.query("SELECT id FROM item_stock_variants WHERE item_id=$1 AND is_default=true",[item])).rows[0].id;
 const packed=(await c.query("INSERT INTO item_stock_variants(item_id,variant_code,variant_name_ar,presentation_type,package_weight_kg) VALUES($1,$2,'كيس 25 كيلو','PACKAGED',25) RETURNING id",[item,code("BAG")])).rows[0].id;
 await c.query("SELECT eastern_post_stock_movement($1,CURRENT_DATE,$2,$3,'RECEIPT',100,'TONNE',1000,'TEST',NULL,'رصيد افتتاحي')",[code("OPEN"),item,wh1]);
 const cash=(await c.query("INSERT INTO cash_accounts(code,name_ar,account_id,currency_code,channel) VALUES($1,'صندوق اختبار',$2,'USD','CASH') RETURNING id",[code("CASH"),asset])).rows[0].id;
 const operation=(await c.query("SELECT eastern_post_packaging_operation($1,CURRENT_DATE,$2,$3,$4,$5,$6,50,'TONNE',$7::jsonb,$8,'اختبار تغليف ونقل') AS id",
 [code("PACK"),item,bulk,packed,wh1,wh2,JSON.stringify([{description:"أجور تكييس",cost_type:"PACKAGING",currency_code:"USD",exchange_rate:1,amount_currency:100,amount_usd:100,offset_account_id:asset}]),user])).rows[0].id;
 const source=(await c.query("SELECT quantity_on_hand_base FROM eastern_stock_by_warehouse WHERE item_id=$1 AND stock_variant_id=$2 AND warehouse_id=$3",[item,bulk,wh1])).rows[0];
 const packedStock=(await c.query("SELECT quantity_on_hand_base,inventory_value_usd FROM eastern_stock_by_warehouse WHERE item_id=$1 AND stock_variant_id=$2 AND warehouse_id=$3",[item,packed,wh2])).rows[0];
 if(Number(source?.quantity_on_hand_base)!==50)throw new Error("Bulk remainder should be 50 tonnes");
 if(Number(packedStock?.quantity_on_hand_base)!==50||Number(packedStock?.inventory_value_usd)!==50100)throw new Error("Packaged stock must be 50 tonnes at $50,100 carrying value");
 await c.query("SELECT eastern_transfer_stock_variant($1,CURRENT_DATE,$2,$3,$4,$5,10,'TONNE','نقل مكيس')",[code("TRF"),item,packed,wh2,wh3]);
 const moved=(await c.query("SELECT quantity_on_hand_base FROM eastern_stock_by_warehouse WHERE item_id=$1 AND stock_variant_id=$2 AND warehouse_id=$3",[item,packed,wh3])).rows[0];
 if(Number(moved?.quantity_on_hand_base)!==10)throw new Error("Packaged transfer failed");
 const voucher=(await c.query("SELECT eastern_post_cash_voucher($1,'PAYMENT',CURRENT_DATE,$2,'USD',1,$3::jsonb,NULL,'سند دفع اختبار',$4) AS id",
 [code("PAY"),cash,JSON.stringify([{account_id:expense,amount_currency:20,amount_usd:20,description:"مصروف اختبار"}]),user])).rows[0].id;
 const gl=(await c.query("SELECT round(sum(jl.debit_usd),2) d,round(sum(jl.credit_usd),2) cr FROM journal_lines jl JOIN journal_entries je ON je.id=jl.journal_entry_id WHERE je.status='POSTED' AND je.source_id IN ($1,$2)",[operation,voucher])).rows[0];
 if(Number(gl.d)!==Number(gl.cr))throw new Error("Packaging and cash voucher journals are not balanced");
 const rls=(await c.query("SELECT count(*) total,count(*) FILTER(WHERE relrowsecurity) enabled FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='r'")).rows[0];
 if(Number(rls.total)!==Number(rls.enabled))throw new Error("RLS is not enabled for all public tables");
 const grants=(await c.query("SELECT has_table_privilege('anon','public.accounts','SELECT') a,has_table_privilege('authenticated','public.accounts','SELECT') u,has_table_privilege('service_role','public.accounts','SELECT') s")).rows[0];
 if(grants.a||grants.u||!grants.s)throw new Error("Database role grants are incorrect");
 console.log("PASS: 100t bulk -> 50t bulk + 50t packaged; extra costs capitalized; transfer to another warehouse; payment voucher posted; GL balanced; RLS verified");
 await c.query("ROLLBACK");
}catch(e){await c.query("ROLLBACK");console.error(e);process.exitCode=1;}
finally{c.release();await pool.end();}
