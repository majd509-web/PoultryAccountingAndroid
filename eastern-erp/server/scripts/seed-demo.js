import "dotenv/config";
import pg from "pg";
const {Pool}=pg;
const pool=new Pool({connectionString:process.env.DATABASE_URL,ssl:process.env.PGSSLMODE==="require"?{rejectUnauthorized:true}:undefined});
const client=await pool.connect();
async function account(code){const r=await client.query("SELECT id FROM accounts WHERE code=$1",[code]);if(!r.rows[0])throw new Error("Missing account "+code);return r.rows[0].id;}
async function party(code,name,type,control,phone){const r=await client.query(`
 INSERT INTO counterparties(party_code,name_ar,party_type,control_account_id,phone)
 VALUES($1,$2,$3,$4,$5)
 ON CONFLICT(party_code) DO UPDATE SET name_ar=EXCLUDED.name_ar,party_type=EXCLUDED.party_type,control_account_id=EXCLUDED.control_account_id,phone=EXCLUDED.phone
 RETURNING id`,[code,name,type,control,phone]);return r.rows[0].id;}
async function warehouse(code,name,manager){const r=await client.query(`
 INSERT INTO warehouses(code,name_ar,location,manager_name) VALUES($1,$2,'مرفأ ومركز توزيع تجريبي',$3)
 ON CONFLICT(code) DO UPDATE SET name_ar=EXCLUDED.name_ar,manager_name=EXCLUDED.manager_name RETURNING id`,[code,name,manager]);return r.rows[0].id;}
async function item(sku,name,inventory,vessel,cogs,revenue){const r=await client.query(`
 INSERT INTO items(sku,name_ar,unit_name_ar,base_unit_code,unit_family,default_purchase_unit_code,default_sales_unit_code,inventory_account_id,vessel_inventory_account_id,cogs_account_id,revenue_account_id)
 VALUES($1,$2,'طن','TONNE','MASS','TONNE','KG',$3,$4,$5,$6)
 ON CONFLICT(sku) DO UPDATE SET name_ar=EXCLUDED.name_ar,inventory_account_id=EXCLUDED.inventory_account_id,
 vessel_inventory_account_id=EXCLUDED.vessel_inventory_account_id,cogs_account_id=EXCLUDED.cogs_account_id,revenue_account_id=EXCLUDED.revenue_account_id
 RETURNING id`,[sku,name,inventory,vessel,cogs,revenue]);return r.rows[0].id;}
async function journal(no,date,sourceType,sourceId,description,lines,userId){
 const h=await client.query(`INSERT INTO journal_entries(entry_no,entry_date,source_type,source_id,description,status,created_by)
 VALUES($1,$2,$3,$4,$5,'DRAFT',$6) ON CONFLICT(entry_no) DO UPDATE SET description=EXCLUDED.description RETURNING id,status`,[no,date,sourceType,sourceId,description,userId]);
 if(h.rows[0].status==='POSTED')return h.rows[0].id;
 for(let i=0;i<lines.length;i++){
  const l=lines[i];
  await client.query(`INSERT INTO journal_lines(journal_entry_id,line_no,account_id,party_id,shipment_id,currency_code,exchange_rate,debit_currency,credit_currency,debit_usd,credit_usd,line_description)
  VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)`,[h.rows[0].id,i+1,l.account,l.party||null,l.shipment||null,l.currency||'USD',l.rate||1,l.debit||0,l.credit||0,l.debitUsd||0,l.creditUsd||0,l.description]);
 }
 await client.query("UPDATE journal_entries SET status='POSTED',posted_at=now(),posted_by=$2 WHERE id=$1",[h.rows[0].id,userId]);
 return h.rows[0].id;
}
try{
 await client.query("BEGIN");
 const admin=(await client.query("SELECT id FROM users WHERE username='ciadmin'")).rows[0]?.id;
 if(!admin)throw new Error("CI admin must be created before demo seed");
 const supplierAccount=await account('21101'),customerAccount=await account('11201'),stockAccount=await account('11301'),vesselAccount=await account('11302'),cashUsd=await account('11103'),cashSyp=await account('11101'),cogs=await account('51101'),revenue=await account('41101'),equity=await account('31101'),expenseAccount=await account('61301'),advanceAccount=await account('11202');
 const supplier=await party('DEMO-SUP-01','مؤسسة التوريد الآسيوية','SUPPLIER',supplierAccount,'009631111111');
 const customer=await party('DEMO-CUS-01','شركة الخليج للتجارة','CUSTOMER',customerAccount,'009632222222');
 const clearing=await party('DEMO-CLR-01','مكتب التخليص الدولي','CLEARING_AGENT',supplierAccount,'009633333333');
 const carrier=await party('DEMO-CAR-01','شركة الشحن السريع','CARRIER',supplierAccount,'009634444444');
 const driver=await party('DEMO-DRV-01','السائق سامر','DRIVER',null,'009635555555');
 const mainWh=await warehouse('WH-MAIN','المستودع الرئيسي','أحمد أمين المستودع');
 const secWh=await warehouse('WH-SECOND','مستودع التوزيع','خالد أمين المستودع');
 const rice=await item('RICE-001','رز هندي بسمتي',stockAccount,vesselAccount,cogs,revenue);
 const oil=await item('OIL-001','زيت دوار الشمس',stockAccount,vesselAccount,cogs,revenue);
 const usdCash=(await client.query(`INSERT INTO cash_accounts(code,name_ar,account_id,currency_code,channel) VALUES('USD-01','الصندوق دولار 1',$1,'USD','CASH') ON CONFLICT(code) DO UPDATE SET name_ar=EXCLUDED.name_ar RETURNING id`,[cashUsd])).rows[0].id;
 const sypCash=(await client.query(`INSERT INTO cash_accounts(code,name_ar,account_id,currency_code,channel) VALUES('SYP-01','الصندوق السوري 1',$1,'SYP','CASH') ON CONFLICT(code) DO UPDATE SET name_ar=EXCLUDED.name_ar RETURNING id`,[cashSyp])).rows[0].id;
 await client.query(`INSERT INTO cash_accounts(code,name_ar,account_id,currency_code,channel) VALUES('SHAM-USD','شام كاش دولار',$1,'USD','E_WALLET') ON CONFLICT(code) DO NOTHING`,[await account('11107')]);

 const sh=(await client.query(`INSERT INTO shipments(shipment_no,display_name,direction,vessel_name,port_name,supplier_id,shipment_date,currency_code,exchange_rate,status,created_by)
 VALUES('DEMO-IMP-001','شحنة رز الهند - ديسمبر 2026','IMPORT','AL SHARQ','اللاذقية',$1,'2026-12-01','USD',1,'IN_PROGRESS',$2)
 ON CONFLICT(shipment_no) DO UPDATE SET display_name=EXCLUDED.display_name RETURNING id`,[supplier,admin])).rows[0].id;
 let si=(await client.query("SELECT id FROM shipment_items WHERE shipment_id=$1 AND item_id=$2",[sh,rice])).rows[0]?.id;
 if(!si)si=(await client.query(`INSERT INTO shipment_items(shipment_id,item_id,quantity,unit_price,line_value_currency,line_value_usd) VALUES($1,$2,10,800,8000,8000) RETURNING id`,[sh,rice])).rows[0].id;
 let cost=(await client.query("SELECT id FROM shipment_costs WHERE shipment_id=$1 AND description='تخليص وجمارك - مثال تدريبي'",[sh])).rows[0]?.id;
 if(!cost)cost=(await client.query(`INSERT INTO shipment_costs(shipment_id,cost_date,cost_type,description,payer_id,paid_from_account_id,currency_code,exchange_rate,amount_currency,amount_usd,is_capitalizable)
 VALUES($1,'2026-12-02','CUSTOMS','تخليص وجمارك - مثال تدريبي',$2,$3,'USD',1,600,600,true) RETURNING id`,[sh,clearing,cashUsd])).rows[0].id;
 await client.query("SELECT eastern_allocate_shipment_cost($1,'VALUE')",[cost]);
 const vesselReceived=await client.query("SELECT 1 FROM vessel_inventory_movements WHERE shipment_item_id=$1 AND source_type='SHIPMENT_ITEM' LIMIT 1",[si]);
 if(!vesselReceived.rows.length)await client.query("SELECT eastern_receive_to_vessel('DEMO-VESSEL-RECEIPT',$1,10,'2026-12-03')",[si]);
 await journal('DEMO-OPEN-IMP','2026-12-03','DEMO_OPENING',sh,'إثبات بضاعة مستوردة وتكلفة وصول',[
 {account:vesselAccount,debit:8600,debitUsd:8600,description:'بضاعة على ظهر السفينة بعد تكلفة الوصول'},
 {account:supplierAccount,party:supplier,credit:8000,creditUsd:8000,description:'مستحق المورد الأجنبي'},
 {account:cashUsd,credit:600,creditUsd:600,description:'تكاليف التخليص والجمارك المدفوعة'}
 ],admin);
 const exportShipment=(await client.query(`INSERT INTO shipments(shipment_no,display_name,direction,vessel_name,port_name,customer_id,shipment_date,currency_code,exchange_rate,status,created_by)
 VALUES('DEMO-EXP-001','شحنة تصدير تجريبية - الخليج','EXPORT','EASTERN STAR','ميناء التصدير',$1,'2026-12-05','USD',1,'IN_PROGRESS',$2)
 ON CONFLICT(shipment_no) DO UPDATE SET display_name=EXCLUDED.display_name RETURNING id`,[customer,admin])).rows[0].id;
 if(!(await client.query("SELECT 1 FROM shipment_items WHERE shipment_id=$1 AND item_id=$2",[exportShipment,oil])).rows.length)
 await client.query("INSERT INTO shipment_items(shipment_id,item_id,quantity,unit_price,line_value_currency,line_value_usd) VALUES($1,$2,3,1100,3300,3300)",[exportShipment,oil]);

 const purchase=(await client.query(`INSERT INTO purchase_documents(document_no,document_date,supplier_id,shipment_id,warehouse_id,currency_code,exchange_rate,status,subtotal_currency,subtotal_usd,created_by,notes)
 VALUES('DEMO-PUR-001','2026-12-06',$1,$2,$3,'USD',1,'DRAFT',5500,5500,$4,'مستند شراء تدريبي - استلام مستودع')
 ON CONFLICT(document_no) DO UPDATE SET notes=EXCLUDED.notes RETURNING id`,[supplier,exportShipment,mainWh,admin])).rows[0].id;
 let pl=(await client.query("SELECT id FROM purchase_lines WHERE document_id=$1 AND item_id=$2",[purchase,oil])).rows[0]?.id;
 if(!pl)pl=(await client.query(`INSERT INTO purchase_lines(document_id,item_id,quantity,entered_quantity,entered_unit_code,unit_price_currency,line_total_currency,line_total_usd)
 VALUES($1,$2,5,5000,'KG',1.1,5500,5500) RETURNING id`,[purchase,oil])).rows[0].id;
 const stockReceipt=await client.query("SELECT 1 FROM inventory_movements WHERE source_type='DEMO_PURCHASE' AND source_id=$1",[pl]);
 if(!stockReceipt.rows.length)await client.query("SELECT eastern_post_stock_movement('DEMO-OIL-RECEIPT','2026-12-06',$1,$2,'RECEIPT',5,'TONNE',1100,'DEMO_PURCHASE',$3,'استلام زيت تدريبي')",[oil,mainWh,pl]);
 await journal('DEMO-OPEN-PUR','2026-12-06','DEMO_PURCHASE',purchase,'إثبات بضاعة مشتراة للمستودع',[
 {account:stockAccount,debit:5500,debitUsd:5500,description:'مخزون المستودع'},
 {account:supplierAccount,party:supplier,credit:5500,creditUsd:5500,description:'ذمم المورد'}
 ],admin);

 const vesselSale=(await client.query(`INSERT INTO sales_documents(document_no,document_date,customer_id,shipment_id,sale_channel,warehouse_id,currency_code,exchange_rate,status,subtotal_currency,subtotal_usd,created_by,notes)
 VALUES('DEMO-SAL-V-001','2026-12-07',$1,$2,'VESSEL',NULL,'USD',1,'DRAFT',2000,2000,$3,'بيع تدريبي من ظهر السفينة')
 ON CONFLICT(document_no) DO UPDATE SET notes=EXCLUDED.notes RETURNING id,status`,[customer,sh,admin])).rows[0];
 if(vesselSale.status!=='POSTED'){
  if(!(await client.query("SELECT 1 FROM sales_lines WHERE document_id=$1",[vesselSale.id])).rows.length)
   await client.query(`INSERT INTO sales_lines(document_id,item_id,shipment_item_id,quantity,entered_quantity,entered_unit_code,unit_price_currency,line_total_currency,line_total_usd,cost_of_goods_usd)
   VALUES($1,$2,$3,2,2000,'KG',1,2000,2000,0)`,[vesselSale.id,rice,si]);
  await client.query("SELECT eastern_post_vessel_sale($1,$2)",[vesselSale.id,admin]);
 }

 const warehouseSale=(await client.query(`INSERT INTO sales_documents(document_no,document_date,customer_id,sale_channel,warehouse_id,currency_code,exchange_rate,status,subtotal_currency,subtotal_usd,created_by,notes)
 VALUES('DEMO-SAL-W-001','2026-12-08',$1,'WAREHOUSE',$2,'USD',1,'DRAFT',1300,1300,$3,'بيع تدريبي من المستودع')
 ON CONFLICT(document_no) DO UPDATE SET notes=EXCLUDED.notes RETURNING id,status`,[customer,mainWh,admin])).rows[0];
 if(warehouseSale.status!=='POSTED'){
  if(!(await client.query("SELECT 1 FROM sales_lines WHERE document_id=$1",[warehouseSale.id])).rows.length)
   await client.query(`INSERT INTO sales_lines(document_id,item_id,quantity,entered_quantity,entered_unit_code,unit_price_currency,line_total_currency,line_total_usd,cost_of_goods_usd)
   VALUES($1,$2,1,1000,'KG',1.3,1300,1300,0)`,[warehouseSale.id,oil]);
  await client.query("SELECT eastern_post_warehouse_sale($1,$2)",[warehouseSale.id,admin]);
 }
 if(!(await client.query("SELECT 1 FROM inventory_transfers WHERE transfer_no='DEMO-TRF-001'")).rows.length)
 await client.query("SELECT eastern_transfer_stock('DEMO-TRF-001','2026-12-09',$1,$2,$3,1,'TONNE','مناقلة تدريبية')",[oil,mainWh,secWh]);
 const packedVariant=(await client.query(`INSERT INTO item_stock_variants(item_id,variant_code,variant_name_ar,presentation_type,package_weight_kg)
 VALUES($1,'DEMO-BAG-25','كيس تجريبي 25 كغ','PACKAGED',25)
 ON CONFLICT(item_id,variant_code) DO UPDATE SET variant_name_ar=EXCLUDED.variant_name_ar RETURNING id`,[oil])).rows[0].id;
 if(!(await client.query("SELECT 1 FROM packaging_operations WHERE operation_no='DEMO-PACK-001'")).rows.length)
 await client.query(`SELECT eastern_post_packaging_operation('DEMO-PACK-001','2026-12-10',$1,
  (SELECT id FROM item_stock_variants WHERE item_id=$1 AND is_default=true),$2,$3,$4,1,'TONNE',
  $5::jsonb,$6,'تغليف تجريبي ونقل إلى مستودع التوزيع')`,
 [oil,packedVariant,mainWh,secWh,JSON.stringify([{description:'أجور تكييس تجريبية',cost_type:'PACKAGING',currency_code:'USD',exchange_rate:1,amount_currency:25,amount_usd:25,offset_account_id:cashUsd}]),admin]);

 const trip=(await client.query(`INSERT INTO transport_trips(trip_no,shipment_id,carrier_id,driver_id,driver_name,driver_phone,vehicle_no,destination_warehouse_id,receiving_storekeeper,trip_date,freight_cost_usd,payer_party_id,notes)
 VALUES('DEMO-TRIP-001',$1,$2,$3,'سامر أحمد','009635555555','ALEP-12345',$4,'خالد أمين المستودع','2026-12-09',120,$5,'نقل تجريبي من المرفأ إلى المستودع')
 ON CONFLICT(trip_no) DO UPDATE SET notes=EXCLUDED.notes RETURNING id`,[sh,carrier,driver,mainWh,clearing])).rows[0].id;
 const advance=(await client.query(`INSERT INTO advances(advance_no,party_id,shipment_id,cash_account_id,currency_code,exchange_rate,amount_currency,amount_usd,advance_date,status,notes)
 VALUES('DEMO-ADV-001',$1,$2,$3,'USD',1,500,500,'2026-12-02','OPEN','سلفة تخليص - مثال تدريبي')
 ON CONFLICT(advance_no) DO UPDATE SET notes=EXCLUDED.notes RETURNING id`,[clearing,sh,usdCash])).rows[0].id;
 await journal('DEMO-ADV-GL','2026-12-02','ADVANCE',advance,'صرف سلفة للمخلص',[
 {account:advanceAccount,party:clearing,debit:500,debitUsd:500,description:'سلفة المخلص'},
 {account:cashUsd,credit:500,creditUsd:500,description:'الصندوق دولار 1'}
 ],admin);
 const expense=(await client.query(`INSERT INTO expense_documents(expense_no,expense_date,expense_account_id,paid_from_cash_account_id,party_id,currency_code,exchange_rate,amount_currency,amount_usd,description)
 VALUES('DEMO-EXPENSE-001','2026-12-10',$1,$2,NULL,'USD',1,250,250,'مصاريف مكتبية ونثرية - مثال تدريبي')
 ON CONFLICT(expense_no) DO UPDATE SET description=EXCLUDED.description RETURNING id`,[expenseAccount,usdCash])).rows[0].id;
 const expJournal=await journal('DEMO-EXP-GL','2026-12-10','EXPENSE',expense,'مصروفات مكتبية ونثرية',[
 {account:expenseAccount,debit:250,debitUsd:250,description:'مصروف مكتبي'},
 {account:cashUsd,credit:250,creditUsd:250,description:'الصندوق دولار 1'}
 ],admin);
 await client.query("UPDATE expense_documents SET journal_entry_id=$2 WHERE id=$1",[expense,expJournal]);
 const transfer=(await client.query(`INSERT INTO cash_transfers(transfer_no,transfer_date,from_cash_account_id,to_cash_account_id,from_currency,to_currency,from_amount,to_amount,exchange_rate,notes)
 VALUES('DEMO-CASH-001','2026-12-11',$1,$2,'USD','SYP',100,1550000,15500,'تحويل تدريبي من الدولار إلى الليرة')
 ON CONFLICT(transfer_no) DO UPDATE SET notes=EXCLUDED.notes RETURNING id`,[usdCash,sypCash])).rows[0].id;
 const cashJournal=await journal('DEMO-CASH-GL','2026-12-11','CASH_TRANSFER',transfer,'تحويل بين الصناديق بسعر 15500',[
 {account:cashSyp,currency:'SYP',rate:15500,debit:1550000,debitUsd:100,description:'الصندوق السوري 1'},
 {account:cashUsd,credit:100,creditUsd:100,description:'الصندوق دولار 1'}
 ],admin);
 await client.query("UPDATE cash_transfers SET journal_entry_id=$2 WHERE id=$1",[transfer,cashJournal]);
 if(!(await client.query("SELECT 1 FROM cash_vouchers WHERE voucher_no='DEMO-CV-REC-001'")).rows.length)
 await client.query("SELECT eastern_post_cash_voucher('DEMO-CV-REC-001','RECEIPT','2026-12-12',$1,'USD',1,$2::jsonb,$3,'قبض دفعة من العميل - مثال تدريبي',$4)",
 [usdCash,JSON.stringify([{account_id:customerAccount,party_id:customer,amount_currency:300,amount_usd:300,description:'تحصيل من العميل'}]),customer,admin]);
 if(!(await client.query("SELECT 1 FROM cash_vouchers WHERE voucher_no='DEMO-CV-PAY-001'")).rows.length)
 await client.query("SELECT eastern_post_cash_voucher('DEMO-CV-PAY-001','PAYMENT','2026-12-13',$1,'USD',1,$2::jsonb,$3,'دفع أجور نقل - مثال تدريبي',$4)",
 [usdCash,JSON.stringify([{account_id:expenseAccount,party_id:carrier,amount_currency:150,amount_usd:150,description:'أجور نقل مدفوعة'}]),carrier,admin]);
 await client.query("COMMIT");
 console.log("Demo transactions seeded: import, landed costs, vessel receipt/sale, purchase, warehouse receipt/sale, transfer, transport, bulk-to-packaged conversion, advance, expense, FX cash transfer, cash receipt and cash payment vouchers.");
}catch(e){await client.query("ROLLBACK");console.error(e);process.exitCode=1;}
finally{client.release();await pool.end();}
