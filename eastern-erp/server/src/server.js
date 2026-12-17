import "dotenv/config";
import Fastify from "fastify";
import cors from "@fastify/cors";
import helmet from "@fastify/helmet";
import jwt from "@fastify/jwt";
import bcrypt from "bcryptjs";
import { pool, inTransaction } from "./db.js";
import { requireAuth, requirePermission, audit } from "./security.js";

const app = Fastify({ logger: true, bodyLimit: 1024 * 1024, trustProxy: true });
app.decorate("pg", pool);
await app.register(helmet, { contentSecurityPolicy: false });
await app.register(cors, {
  origin: (origin, callback) => {
    const allowed = (process.env.CORS_ORIGINS || "").split(",").map(x=>x.trim()).filter(Boolean);
    if (!origin || origin === "null" || allowed.includes(origin)) return callback(null, true);
    return callback(new Error("Origin is not allowed by CORS"), false);
  },
  credentials: true
});
if (!process.env.JWT_SECRET || process.env.JWT_SECRET.length < 32) throw new Error("JWT_SECRET must be at least 32 characters");
await app.register(jwt, { secret: process.env.JWT_SECRET, sign: { expiresIn: "20m" } });

app.setErrorHandler((error, request, reply) => {
  request.log.error(error);
  if (error.code === "23505") return reply.code(409).send({error:"DUPLICATE",message:"يوجد سجل بنفس الرقم أو الرمز"});
  if (error.code === "23503" || error.code === "23514" || error.code === "P0001")
    return reply.code(422).send({error:"VALIDATION",message:error.message});
  return reply.code(error.statusCode || 500).send({error:"SERVER_ERROR",message:error.statusCode && error.statusCode<500 ? error.message : "حدث خطأ داخلي"});
});

app.get("/health", async () => {
  const { rows } = await pool.query("SELECT current_database() AS database, current_setting('server_version') AS postgres_version, now() AS server_time");
  return {status:"ok",service:"eastern-trading-erp-api",database_connection:"connected",database_name:rows[0].database,postgres_version:rows[0].postgres_version,server_time:rows[0].server_time};
});

app.post("/v1/auth/login", async (request, reply) => {
  const { username, password, device_id } = request.body || {};
  if (!username || !password || !device_id) return reply.code(400).send({error:"VALIDATION",message:"اسم المستخدم وكلمة المرور ومعرف الجهاز مطلوبة"});
  const { rows } = await pool.query("SELECT id,username,display_name_ar,password_hash,is_active FROM users WHERE username=$1", [username]);
  const user = rows[0];
  if (!user || !user.is_active || !(await bcrypt.compare(password,user.password_hash)))
    return reply.code(401).send({error:"INVALID_CREDENTIALS",message:"بيانات الدخول غير صحيحة"});
  const permissions = await pool.query(`
    SELECT DISTINCT p.permission_code
    FROM user_roles ur JOIN role_permissions rp ON rp.role_id=ur.role_id
    JOIN permissions p ON p.id=rp.permission_id WHERE ur.user_id=$1
  `,[user.id]);
  const access_token = app.jwt.sign({sub:user.id,username:user.username,permissions:permissions.rows.map(x=>x.permission_code)});
  await pool.query("INSERT INTO audit_log(user_id,action,entity_type,after_data) VALUES($1,'LOGIN','USER',$2)",[user.id,JSON.stringify({device_id})]);
  return {access_token,token_type:"Bearer",expires_in:1200,user:{id:user.id,username:user.username,display_name_ar:user.display_name_ar},permissions:permissions.rows.map(x=>x.permission_code)};
});

app.get("/v1/me",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query("SELECT id,username,display_name_ar FROM users WHERE id=$1 AND is_active=true",[request.user.sub]);
  if(!rows[0]) return {error:"USER_DISABLED"};
  return rows[0];
});

app.get("/v1/accounts",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query("SELECT id,code,name_ar,parent_id,level_no,account_class,normal_side,statement_group,is_postable,is_active,is_control,currency_code FROM accounts WHERE is_active=true ORDER BY code");
  return {data:rows};
});
app.get("/v1/counterparties",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query("SELECT id,party_code,name_ar,party_type,phone,address,control_account_id,is_active FROM counterparties WHERE is_active=true ORDER BY name_ar");
  return {data:rows};
});
app.get("/v1/warehouses",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query("SELECT id,code,name_ar,location,manager_name,is_active FROM warehouses WHERE is_active=true ORDER BY code");
  return {data:rows};
});
app.post("/v1/warehouses",{preHandler:[requireAuth,requirePermission("WAREHOUSE_CREATE")]},async(request,reply)=>{
  const {code,name_ar,location,manager_name}=request.body||{};
  if(!code||!name_ar) return reply.code(400).send({error:"VALIDATION",message:"رمز واسم المستودع مطلوبان"});
  const result=await inTransaction(async client=>{
    const {rows}=await client.query("INSERT INTO warehouses(code,name_ar,location,manager_name) VALUES($1,$2,$3,$4) RETURNING *",[code,name_ar,location||null,manager_name||null]);
    await audit(request,client,"CREATE","WAREHOUSE",rows[0].id,{code,name_ar});
    return rows[0];
  });
  return reply.code(201).send(result);
});
app.get("/v1/items",{preHandler:requireAuth},async request=>{
  const q=(request.query?.q||"").trim();
  const {rows}=await pool.query(`
    SELECT i.id,i.sku,i.name_ar,i.base_unit_code,i.unit_family,i.default_purchase_unit_code,
      i.default_sales_unit_code,i.barcode,i.description,i.manufacturer,c.name_ar AS category_name,
      i.inventory_account_id,i.vessel_inventory_account_id,i.cogs_account_id,i.revenue_account_id,i.is_active
    FROM items i LEFT JOIN item_categories c ON c.id=i.category_id WHERE i.is_active=true AND ($1='' OR i.sku ILIKE '%'||$1||'%' OR i.name_ar ILIKE '%'||$1||'%' OR COALESCE(i.barcode,'') ILIKE '%'||$1||'%')
    ORDER BY i.name_ar LIMIT 500
  `,[q]);
  return {data:rows};
});
app.post("/v1/items",{preHandler:[requireAuth,requirePermission("ITEM_CREATE")]},async(request,reply)=>{
  const b=request.body||{};
  if(!b.sku||!b.name_ar||!b.base_unit_code||!b.inventory_account_id||!b.cogs_account_id||!b.revenue_account_id)
    return reply.code(400).send({error:"VALIDATION",message:"بيانات المادة وحساباتها ووحدة الأساس مطلوبة"});
  const result=await inTransaction(async client=>{
    const {rows}=await client.query(`
      INSERT INTO items(sku,name_ar,base_unit_code,unit_family,default_purchase_unit_code,default_sales_unit_code,category_id,barcode,description,manufacturer,inventory_account_id,vessel_inventory_account_id,cogs_account_id,revenue_account_id)
      VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) RETURNING *
    `,[b.sku,b.name_ar,b.base_unit_code,b.unit_family|| (["KG","TONNE"].includes(b.base_unit_code)?"MASS":"COUNT"),b.default_purchase_unit_code||b.base_unit_code,b.default_sales_unit_code||b.base_unit_code,b.category_id||null,b.barcode||null,b.description||null,b.manufacturer||null,b.inventory_account_id,b.vessel_inventory_account_id||null,b.cogs_account_id,b.revenue_account_id]);
    await audit(request,client,"CREATE","ITEM",rows[0].id,{sku:b.sku,name_ar:b.name_ar});
    return rows[0];
  });
  return reply.code(201).send(result);
});
app.get("/v1/shipments",{preHandler:requireAuth},async request=>{
  const direction=request.query?.direction||null;
  const q=(request.query?.q||"").trim();
  const {rows}=await pool.query(`
    SELECT s.*,sp.name_ar AS supplier_name,cu.name_ar AS customer_name
    FROM shipments s
    LEFT JOIN counterparties sp ON sp.id=s.supplier_id
    LEFT JOIN counterparties cu ON cu.id=s.customer_id
    WHERE ($1::text IS NULL OR s.direction=$1)
      AND ($2='' OR s.shipment_no ILIKE '%'||$2||'%' OR s.display_name ILIKE '%'||$2||'%'
        OR COALESCE(s.customs_declaration_no,'') ILIKE '%'||$2||'%'
        OR COALESCE(s.declared_quantity_tonnes::text,'') ILIKE '%'||$2||'%')
    ORDER BY s.shipment_date DESC,s.created_at DESC LIMIT 500
  `,[direction,q]);
  return {data:rows};
});
app.post("/v1/shipments",{preHandler:[requireAuth,requirePermission("SHIPMENT_CREATE")]},async(request,reply)=>{
  const b=request.body||{};
  if(!b.shipment_no||!b.display_name||!b.direction||!b.shipment_date||!b.currency_code||!b.exchange_rate)
    return reply.code(400).send({error:"VALIDATION",message:"رقم الشحنة واسمها واتجاهها وتاريخها وعملتها وسعر الصرف مطلوبة"});
  const {rows}=await pool.query(`
    INSERT INTO shipments(shipment_no,display_name,direction,shipment_date,currency_code,exchange_rate,supplier_id,customer_id,vessel_name,port_name,customs_declaration_no,declared_quantity_tonnes,created_by)
    VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13) RETURNING *
  `,[b.shipment_no,b.display_name,b.direction,b.shipment_date,b.currency_code,b.exchange_rate,b.supplier_id||null,b.customer_id||null,b.vessel_name||null,b.port_name||null,b.customs_declaration_no||null,b.declared_quantity_tonnes||null,request.user.sub]);
  await pool.query("INSERT INTO audit_log(user_id,action,entity_type,entity_id,after_data) VALUES($1,'CREATE','SHIPMENT',$2,$3)",[request.user.sub,rows[0].id,JSON.stringify({shipment_no:b.shipment_no})]);
  return reply.code(201).send(rows[0]);
});
app.post("/v1/purchases",{preHandler:[requireAuth,requirePermission("PURCHASE_CREATE")]},async(request,reply)=>{
  const b=request.body||{};
  if(!b.document_no||!b.document_date||!b.supplier_id||!b.warehouse_id||!b.currency_code||!b.exchange_rate||!Array.isArray(b.lines)||!b.lines.length)
    return reply.code(400).send({error:"VALIDATION",message:"بيانات فاتورة الشراء والمستودع وبنود المواد مطلوبة"});
  const result=await inTransaction(async client=>{
    const {rows}=await client.query(`
      INSERT INTO purchase_documents(document_no,document_date,supplier_id,shipment_id,warehouse_id,currency_code,exchange_rate,status,subtotal_currency,subtotal_usd,created_by,notes)
      VALUES($1,$2,$3,NULL,$4,$5,$6,'DRAFT',$7,$8,$9,$10) RETURNING *
    `,[b.document_no,b.document_date,b.supplier_id,b.warehouse_id,b.currency_code,b.exchange_rate,b.subtotal_currency,b.subtotal_usd,request.user.sub,b.notes||null]);
    const doc=rows[0];
    for(const line of b.lines){
      await client.query(`
        INSERT INTO purchase_lines(document_id,item_id,quantity,entered_quantity,entered_unit_code,unit_price_currency,line_total_currency,line_total_usd)
        VALUES($1,$2,$3,$4,$5,$6,$7,$8)
      `,[doc.id,line.item_id,line.quantity,line.entered_quantity,line.entered_unit_code,line.unit_price_currency,line.line_total_currency,line.line_total_usd]);
    }
    await audit(request,client,"CREATE","PURCHASE",doc.id,{document_no:b.document_no,lines:b.lines.length});
    return doc;
  });
  return reply.code(201).send(result);
});
app.get("/v1/purchases",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query(`
    SELECT d.*,p.name_ar AS supplier_name,w.name_ar AS warehouse_name
    FROM purchase_documents d JOIN counterparties p ON p.id=d.supplier_id
    LEFT JOIN warehouses w ON w.id=d.warehouse_id
    ORDER BY d.document_date DESC,d.created_at DESC LIMIT 500
  `);
  return {data:rows};
});
app.post("/v1/sales",{preHandler:[requireAuth,requirePermission("SALES_CREATE")]},async(request,reply)=>{
  const b=request.body||{};
  if(!b.document_no||!b.document_date||!b.customer_id||!b.sale_channel||!b.currency_code||!b.exchange_rate||!Array.isArray(b.lines)||!b.lines.length)
    return reply.code(400).send({error:"VALIDATION",message:"بيانات فاتورة البيع وبنود المواد مطلوبة"});
  if(b.sale_channel==="WAREHOUSE"&&!b.warehouse_id) return reply.code(400).send({error:"VALIDATION",message:"حدد مستودع الصرف"});
  if(b.sale_channel==="VESSEL"&&!b.shipment_id) return reply.code(400).send({error:"VALIDATION",message:"حدد الشحنة التي ستباع من ظهرها"});
  const result=await inTransaction(async client=>{
    const {rows}=await client.query(`
      INSERT INTO sales_documents(document_no,document_date,customer_id,shipment_id,sale_channel,warehouse_id,currency_code,exchange_rate,status,subtotal_currency,subtotal_usd,created_by,notes)
      VALUES($1,$2,$3,$4,$5,$6,$7,$8,'DRAFT',$9,$10,$11,$12) RETURNING *
    `,[b.document_no,b.document_date,b.customer_id,b.shipment_id||null,b.sale_channel,b.warehouse_id||null,b.currency_code,b.exchange_rate,b.subtotal_currency,b.subtotal_usd,request.user.sub,b.notes||null]);
    const doc=rows[0];
    for(const line of b.lines){
      await client.query(`
        INSERT INTO sales_lines(document_id,item_id,shipment_item_id,quantity,entered_quantity,entered_unit_code,unit_price_currency,line_total_currency,line_total_usd,cost_of_goods_usd,stock_variant_id)
        VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,0,$10)
      `,[doc.id,line.item_id,line.shipment_item_id||null,line.quantity,line.entered_quantity,line.entered_unit_code,line.unit_price_currency,line.line_total_currency,line.line_total_usd,line.stock_variant_id||null]);
    }
    await audit(request,client,"CREATE","SALE",doc.id,{document_no:b.document_no,lines:b.lines.length});
    return doc;
  });
  return reply.code(201).send(result);
});
app.get("/v1/sales",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query(`
    SELECT d.*,p.name_ar AS customer_name,w.name_ar AS warehouse_name
    FROM sales_documents d JOIN counterparties p ON p.id=d.customer_id
    LEFT JOIN warehouses w ON w.id=d.warehouse_id
    ORDER BY d.document_date DESC,d.created_at DESC LIMIT 500
  `);
  return {data:rows};
});
app.get("/v1/transport",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query(`
    SELECT t.*,c.name_ar AS carrier_name,w.name_ar AS warehouse_name
    FROM transport_trips t LEFT JOIN counterparties c ON c.id=t.carrier_id
    LEFT JOIN warehouses w ON w.id=t.destination_warehouse_id
    ORDER BY t.trip_date DESC,t.trip_no DESC LIMIT 500
  `);
  return {data:rows};
});
app.get("/v1/cash-accounts",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query(`
    SELECT ca.id,ca.code,ca.name_ar,ca.currency_code,ca.channel,ca.is_active,
      COALESCE(sum(jl.debit_usd-jl.credit_usd) FILTER(WHERE je.status='POSTED'),0)::numeric(20,2) AS balance_usd
    FROM cash_accounts ca LEFT JOIN journal_lines jl ON jl.account_id=ca.account_id
    LEFT JOIN journal_entries je ON je.id=jl.journal_entry_id
    GROUP BY ca.id ORDER BY ca.code
  `);
  return {data:rows};
});
app.get("/v1/advances",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query(`
    SELECT a.*,p.name_ar AS party_name,c.name_ar AS cash_account_name
    FROM advances a JOIN counterparties p ON p.id=a.party_id
    JOIN cash_accounts c ON c.id=a.cash_account_id
    ORDER BY a.advance_date DESC,a.advance_no DESC LIMIT 500
  `);
  return {data:rows};
});
app.get("/v1/expenses",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query(`
    SELECT e.*,a.name_ar AS expense_account_name,c.name_ar AS cash_account_name,p.name_ar AS party_name
    FROM expense_documents e JOIN accounts a ON a.id=e.expense_account_id
    JOIN cash_accounts c ON c.id=e.paid_from_cash_account_id
    LEFT JOIN counterparties p ON p.id=e.party_id
    ORDER BY e.expense_date DESC,e.expense_no DESC LIMIT 500
  `);
  return {data:rows};
});
app.get("/v1/backup-runs",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query("SELECT id,started_at,completed_at,destination,encrypted,status,checksum_sha256,object_reference FROM backup_runs ORDER BY started_at DESC LIMIT 100");
  return {data:rows};
});
app.get("/v1/journals",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query("SELECT id,entry_no,entry_date,source_type,description,status,posted_at FROM journal_entries ORDER BY entry_date DESC,entry_no DESC LIMIT 500");
  return {data:rows};
});
app.get("/v1/dashboard/summary",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query(`
    SELECT
      (SELECT count(*) FROM shipments WHERE status NOT IN ('CLOSED','CANCELLED'))::int AS active_shipments,
      (SELECT count(*) FROM cash_accounts WHERE is_active=true)::int AS active_cash_accounts,
      (SELECT count(*) FROM warehouses WHERE is_active=true)::int AS active_warehouses,
      (SELECT count(*) FROM sales_documents WHERE status='POSTED')::int AS posted_sales,
      (SELECT COALESCE(sum(inventory_value_usd),0) FROM eastern_stock_by_warehouse)::numeric(20,2) AS stock_value_usd,
      (SELECT COALESCE(sum(CASE WHEN a.account_class='REVENUE' THEN jl.credit_usd-jl.debit_usd ELSE 0 END),0)
       -COALESCE(sum(CASE WHEN a.account_class='COGS' THEN jl.debit_usd-jl.credit_usd ELSE 0 END),0)
       -COALESCE(sum(CASE WHEN a.account_class='EXPENSE' THEN jl.debit_usd-jl.credit_usd ELSE 0 END),0)
       FROM journal_lines jl JOIN journal_entries je ON je.id=jl.journal_entry_id AND je.status='POSTED'
       JOIN accounts a ON a.id=jl.account_id)::numeric(20,2) AS net_profit_usd
  `);
  return rows[0];
});
app.get("/v1/stock/by-warehouse",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query("SELECT * FROM eastern_stock_by_warehouse ORDER BY warehouse_name,item_name_ar,variant_code");
  return {data:rows};
});
app.get("/v1/items/:id/stock-variants",{preHandler:requireAuth},async request=>{
  const {rows}=await pool.query("SELECT id,item_id,variant_code,variant_name_ar,presentation_type,package_weight_kg,is_default,is_active FROM item_stock_variants WHERE item_id=$1 AND is_active=true ORDER BY is_default DESC,variant_name_ar",[request.params.id]);
  return {data:rows};
});
app.post("/v1/items/:id/stock-variants",{preHandler:[requireAuth,requirePermission("PACKAGING_CREATE")]},async(request,reply)=>{
  const b=request.body||{};
  if(!b.variant_code||!b.variant_name_ar||b.presentation_type!=="PACKAGED"||!b.package_weight_kg||Number(b.package_weight_kg)<=0)
    return reply.code(400).send({error:"VALIDATION",message:"رمز وشكل التعبئة ووزن العبوة مطلوبان"});
  const {rows}=await pool.query("INSERT INTO item_stock_variants(item_id,variant_code,variant_name_ar,presentation_type,package_weight_kg,is_default) VALUES($1,$2,$3,'PACKAGED',$4,false) RETURNING *",[request.params.id,b.variant_code,b.variant_name_ar,b.package_weight_kg]);
  await audit(request,pool,"CREATE","STOCK_VARIANT",rows[0].id,{item_id:request.params.id,variant_code:b.variant_code});
  return reply.code(201).send(rows[0]);
});
app.get("/v1/packaging",{preHandler:requireAuth},async request=>{
 const {rows}=await pool.query(`SELECT p.*,i.name_ar AS item_name_ar,sv.variant_name_ar AS source_variant_name,tv.variant_name_ar AS target_variant_name,sw.name_ar AS source_warehouse_name,dw.name_ar AS destination_warehouse_name
 FROM packaging_operations p JOIN items i ON i.id=p.item_id
 JOIN item_stock_variants sv ON sv.id=p.source_variant_id JOIN item_stock_variants tv ON tv.id=p.target_variant_id
 JOIN warehouses sw ON sw.id=p.source_warehouse_id JOIN warehouses dw ON dw.id=p.destination_warehouse_id
 ORDER BY p.operation_date DESC,p.created_at DESC LIMIT 500`);
 return {data:rows};
});
app.post("/v1/packaging",{preHandler:[requireAuth,requirePermission("PACKAGING_CREATE")]},async(request,reply)=>{
 const b=request.body||{};
 if(!b.operation_no||!b.operation_date||!b.item_id||!b.source_variant_id||!b.target_variant_id||!b.source_warehouse_id||!b.destination_warehouse_id||!b.quantity||!b.unit_code||!Array.isArray(b.costs))
  return reply.code(400).send({error:"VALIDATION",message:"بيانات سند التغليف والمستودعين والكمية والتكاليف مطلوبة"});
 const {rows}=await pool.query("SELECT eastern_post_packaging_operation($1,$2,$3,$4,$5,$6,$7,$8,$9,$10::jsonb,$11,$12) AS operation_id",
 [b.operation_no,b.operation_date,b.item_id,b.source_variant_id,b.target_variant_id,b.source_warehouse_id,b.destination_warehouse_id,b.quantity,b.unit_code,JSON.stringify(b.costs),request.user.sub,b.notes||null]);
 await audit(request,pool,"POST","PACKAGING",rows[0].operation_id,{operation_no:b.operation_no,quantity:b.quantity});
 return reply.code(201).send({operation_id:rows[0].operation_id,status:"POSTED"});
});
app.post("/v1/inventory/transfers/variant",{preHandler:[requireAuth,requirePermission("INVENTORY_TRANSFER")]},async(request,reply)=>{
 const b=request.body||{};
 if(!b.stock_variant_id)return reply.code(400).send({error:"VALIDATION",message:"حدد شكل المخزون المطلوب نقله"});
 const {rows}=await pool.query("SELECT eastern_transfer_stock_variant($1,$2,$3,$4,$5,$6,$7,$8,$9) AS transfer_id",[b.transfer_no,b.transfer_date,b.item_id,b.stock_variant_id,b.from_warehouse_id,b.to_warehouse_id,b.quantity,b.unit_code,b.notes||null]);
 return reply.code(201).send({transfer_id:rows[0].transfer_id});
});
app.get("/v1/cash-vouchers",{preHandler:requireAuth},async request=>{
 const {rows}=await pool.query(`SELECT v.*,c.name_ar AS cash_account_name,p.name_ar AS party_name
 FROM cash_vouchers v JOIN cash_accounts c ON c.id=v.cash_account_id
 LEFT JOIN counterparties p ON p.id=v.party_id ORDER BY v.voucher_date DESC,v.voucher_no DESC LIMIT 500`);
 return {data:rows};
});
app.post("/v1/cash-vouchers",{preHandler:[requireAuth,async(request,reply)=>{
 const code=request.body?.voucher_type==="RECEIPT"?"CASH_RECEIPT_CREATE":"CASH_PAYMENT_CREATE";
 return requirePermission(code)(request,reply);
}]},async(request,reply)=>{
 const b=request.body||{};
 if(!b.voucher_no||!["RECEIPT","PAYMENT"].includes(b.voucher_type)||!b.voucher_date||!b.cash_account_id||!b.currency_code||!b.exchange_rate||!Array.isArray(b.lines)||!b.lines.length)
  return reply.code(400).send({error:"VALIDATION",message:"بيانات سند القبض أو الدفع والحسابات مطلوبة"});
 const {rows}=await pool.query("SELECT eastern_post_cash_voucher($1,$2,$3,$4,$5,$6,$7::jsonb,$8,$9,$10) AS voucher_id",
 [b.voucher_no,b.voucher_type,b.voucher_date,b.cash_account_id,b.currency_code,b.exchange_rate,JSON.stringify(b.lines),b.party_id||null,b.description||"سند نقدي",request.user.sub]);
 await audit(request,pool,"POST","CASH_VOUCHER",rows[0].voucher_id,{voucher_no:b.voucher_no,voucher_type:b.voucher_type});
 return reply.code(201).send({voucher_id:rows[0].voucher_id,status:"POSTED"});
});
app.get("/v1/reports/trial-balance",{preHandler:requireAuth},async request=>{
  const from=request.query?.from||"1900-01-01",to=request.query?.to||"2999-12-31";
  const {rows}=await pool.query(`
    SELECT a.id,a.code,a.name_ar,a.account_class,a.normal_side,
      COALESCE(sum(jl.debit_usd) FILTER (WHERE je.id IS NOT NULL),0)::numeric(20,2) debit_usd,
      COALESCE(sum(jl.credit_usd) FILTER (WHERE je.id IS NOT NULL),0)::numeric(20,2) credit_usd,
      (COALESCE(sum(jl.debit_usd) FILTER (WHERE je.id IS NOT NULL),0)-COALESCE(sum(jl.credit_usd) FILTER (WHERE je.id IS NOT NULL),0))::numeric(20,2) balance_usd
    FROM accounts a LEFT JOIN journal_lines jl ON jl.account_id=a.id
    LEFT JOIN journal_entries je ON je.id=jl.journal_entry_id AND je.status='POSTED' AND je.entry_date BETWEEN $1 AND $2
    WHERE a.is_active=true GROUP BY a.id ORDER BY a.code
  `,[from,to]);
  return {data:rows};
});

app.post("/v1/purchases/:id/post",{preHandler:[requireAuth,requirePermission("PURCHASE_POST")]},async(request,reply)=>{
  const {rows}=await pool.query("SELECT eastern_post_purchase_document($1,$2) AS journal_entry_id",[request.params.id,request.user.sub]);
  return reply.send({status:"POSTED",journal_entry_id:rows[0].journal_entry_id});
});
app.post("/v1/sales/:id/post",{preHandler:[requireAuth,requirePermission("SALES_POST")]},async(request,reply)=>{
  const {rows}=await pool.query("SELECT eastern_post_warehouse_sale($1,$2) AS journal_entry_id",[request.params.id,request.user.sub]);
  return reply.send({status:"POSTED",journal_entry_id:rows[0].journal_entry_id});
});
app.post("/v1/sales/:id/post-vessel",{preHandler:[requireAuth,requirePermission("SALES_POST")]},async(request,reply)=>{
  const {rows}=await pool.query("SELECT eastern_post_vessel_sale($1,$2) AS journal_entry_id",[request.params.id,request.user.sub]);
  return reply.send({status:"POSTED",journal_entry_id:rows[0].journal_entry_id});
});
app.post("/v1/shipments/:id/allocate-costs",{preHandler:[requireAuth,requirePermission("SHIPMENT_COST_ALLOCATE")]},async(request,reply)=>{
  const {cost_id,basis}=request.body||{};
  if(!cost_id||!["VALUE","QUANTITY"].includes(basis)) return reply.code(400).send({error:"VALIDATION",message:"معرف التكلفة وأساس توزيع صحيح مطلوبان"});
  const {rows}=await pool.query("SELECT eastern_allocate_shipment_cost($1,$2) AS allocated_total_usd",[cost_id,basis]);
  return reply.send({allocated_total_usd:rows[0].allocated_total_usd});
});
app.post("/v1/inventory/transfers",{preHandler:[requireAuth,requirePermission("INVENTORY_TRANSFER")]},async(request,reply)=>{
  const b=request.body||{};
  const {rows}=await pool.query("SELECT eastern_transfer_stock($1,$2,$3,$4,$5,$6,$7,$8) AS transfer_id",[b.transfer_no,b.transfer_date,b.item_id,b.from_warehouse_id,b.to_warehouse_id,b.quantity,b.unit_code,b.notes||null]);
  return reply.code(201).send({transfer_id:rows[0].transfer_id});
});
app.post("/v1/admin/reset-operational-data",{preHandler:[requireAuth,requirePermission("RESET_OPERATIONAL_DATA")]},async(request,reply)=>{
  const b=request.body||{};
  if(!b.backup_run_id||b.confirmation!=="تصفير جميع الحركات"||!b.reason)
    return reply.code(400).send({error:"VALIDATION",message:"يلزم رقم نسخة احتياطية وعبارة التأكيد والسبب"});
  const {rows}=await pool.query("SELECT eastern_reset_operational_data($1,$2,$3,$4) AS result",[request.user.sub,b.backup_run_id,b.confirmation,b.reason]);
  return reply.send(rows[0].result);
});

const port=Number(process.env.PORT||8080);
await app.listen({host:"0.0.0.0",port});
process.on("SIGTERM",async()=>{await app.close();await pool.end();});
