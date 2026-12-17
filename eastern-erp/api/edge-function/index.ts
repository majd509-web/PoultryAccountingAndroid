import postgres from "npm:postgres@3.4.5";
import bcrypt from "npm:bcryptjs@2.4.3";
import { SignJWT, jwtVerify } from "npm:jose@5.9.6";

const databaseUrl = Deno.env.get("SUPABASE_DB_URL");
if (!databaseUrl) throw new Error("SUPABASE_DB_URL is missing");
const db = postgres(databaseUrl, { max: 1, prepare: false, ssl: "require", connect_timeout: 15, idle_timeout: 20 });
const config = await db.unsafe("SELECT secret_value FROM public.api_runtime_config WHERE config_key='JWT_SECRET'");
if (!config.length) throw new Error("API signing secret is not configured");
const jwtKey = new TextEncoder().encode(config[0].secret_value);
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Content-Type": "application/json; charset=utf-8"
};
const json = (body, status=200) => new Response(JSON.stringify(body), { status, headers: cors });
const fail = (message,status=400,code="VALIDATION") => json({error:code,message},status);
const bodyOf = async req => { try { return await req.json(); } catch { return {}; } };
const query = async (text,params=[]) => await db.unsafe(text,params);
const audit = async (user,action,type,id,data={}) => query(
 "INSERT INTO public.audit_log(user_id,action,entity_type,entity_id,after_data) VALUES($1,$2,$3,$4,$5::jsonb)",
 [user,action,type,id,JSON.stringify(data)]
);
async function authenticate(req) {
 const h=req.headers.get("authorization")||"";
 if(!h.startsWith("Bearer ")) throw Object.assign(new Error("يلزم تسجيل الدخول"),{status:401});
 const {payload}=await jwtVerify(h.slice(7),jwtKey,{algorithms:["HS256"]});
 if(!payload.sub) throw Object.assign(new Error("جلسة الدخول غير صالحة"),{status:401});
 const users=await query("SELECT id,username,display_name_ar FROM public.users WHERE id=$1 AND is_active=true",[payload.sub]);
 if(!users.length) throw Object.assign(new Error("المستخدم غير فعال"),{status:401});
 const perms=await query("SELECT DISTINCT p.permission_code FROM user_roles ur JOIN role_permissions rp ON rp.role_id=ur.role_id JOIN permissions p ON p.id=rp.permission_id WHERE ur.user_id=$1",[payload.sub]);
 return {id:users[0].id,username:users[0].username,display_name_ar:users[0].display_name_ar,permissions:perms.map(x=>x.permission_code)};
}
function permission(user,code) {
 if(!user.permissions.includes(code)) throw Object.assign(new Error("لا تملك صلاحية تنفيذ هذه العملية"),{status:403});
}
const n=(v)=>v===undefined||v===null||v===""?null:Number(v);
const routeId=path=>decodeURIComponent(path.split("/").filter(Boolean).at(-1)||"");
async function login(req) {
 const b=await bodyOf(req);
 if(!b.username||!b.password||!b.device_id) return fail("اسم المستخدم وكلمة المرور ومعرف الجهاز مطلوبة",400);
 const rows=await query("SELECT id,username,display_name_ar,password_hash,is_active FROM public.users WHERE username=$1",[b.username]);
 const user=rows[0];
 if(!user||!user.is_active||!(await bcrypt.compare(b.password,user.password_hash))) return fail("بيانات الدخول غير صحيحة",401,"INVALID_CREDENTIALS");
 const perms=await query("SELECT DISTINCT p.permission_code FROM user_roles ur JOIN role_permissions rp ON rp.role_id=ur.role_id JOIN permissions p ON p.id=rp.permission_id WHERE ur.user_id=$1",[user.id]);
 const permissions=perms.map(x=>x.permission_code);
 const access_token=await new SignJWT({username:user.username,permissions})
  .setProtectedHeader({alg:"HS256"}).setSubject(user.id).setIssuedAt().setExpirationTime("20m").sign(jwtKey);
 await query("INSERT INTO audit_log(user_id,action,entity_type,after_data) VALUES($1,'LOGIN','USER',$2::jsonb)",[user.id,JSON.stringify({device_id:b.device_id})]);
 return json({access_token,token_type:"Bearer",expires_in:1200,user:{id:user.id,username:user.username,display_name_ar:user.display_name_ar},permissions});
}
async function handle(req) {
 if(req.method==="OPTIONS") return new Response("ok",{headers:cors});
 const url=new URL(req.url);
 const marker="/eastern-api";
 const at=url.pathname.indexOf(marker);
 const path=at>=0?url.pathname.slice(at+marker.length):url.pathname;
 if(req.method==="GET"&&path==="/health"){
  const r=await query("SELECT current_database() AS database,current_setting('server_version') AS postgres_version,now() AS server_time");
  return json({status:"ok",service:"eastern-trading-erp-api",database_connection:"connected",database_name:r[0].database,postgres_version:r[0].postgres_version,server_time:r[0].server_time});
 }

 if(req.method==="POST"&&path==="/v1/auth/bootstrap-admin"){
  const b=await bodyOf(req);
  if(!b.setup_code||!b.username||!b.display_name_ar||!b.password||b.password.length<12)return fail("رمز التهيئة واسم المستخدم والاسم وكلمة مرور لا تقل عن 12 خانة مطلوبة");
  const setup=await query("SELECT secret_value FROM api_runtime_config WHERE config_key='ADMIN_SETUP_CODE'");
  if(!setup.length||setup[0].secret_value!==b.setup_code)return fail("رمز التهيئة غير صحيح أو سبق استخدامه",403,"INVALID_SETUP_CODE");
  const user=await db.begin(async tx=>{
   await tx.unsafe("SELECT pg_advisory_xact_lock(hashtextextended('EASTERN_FIRST_ADMIN_SETUP',0))");
   const count=await tx.unsafe("SELECT count(*)::int AS n FROM users");
   if(Number(count[0].n)>0)throw Object.assign(new Error("تم إنشاء مستخدمين بالفعل؛ التهيئة الأولى مغلقة"),{status:409});
   const hash=await bcrypt.hash(b.password,12);
   const rows=await tx.unsafe("INSERT INTO users(username,display_name_ar,password_hash,is_active) VALUES($1,$2,$3,true) RETURNING id,username,display_name_ar",[b.username,b.display_name_ar,hash]);
   const roles=await tx.unsafe("INSERT INTO roles(role_name) VALUES('SYSTEM_ADMIN') ON CONFLICT(role_name) DO UPDATE SET role_name=EXCLUDED.role_name RETURNING id");
   await tx.unsafe("INSERT INTO user_roles(user_id,role_id) VALUES($1,$2) ON CONFLICT DO NOTHING",[rows[0].id,roles[0].id]);
   await tx.unsafe("INSERT INTO role_permissions(role_id,permission_id) SELECT $1,id FROM permissions ON CONFLICT DO NOTHING",[roles[0].id]);
   await tx.unsafe("UPDATE api_runtime_config SET secret_value='USED',updated_at=now() WHERE config_key='ADMIN_SETUP_CODE'");
   await tx.unsafe("INSERT INTO audit_log(user_id,action,entity_type,entity_id,after_data) VALUES($1,'INITIAL_ADMIN_SETUP','USER',$1,$2::jsonb)",[rows[0].id,JSON.stringify({username:b.username,all_permissions_granted:true})]);
   return rows[0];
  });
  return json({status:"CREATED",message:"تم إنشاء مدير النظام بنجاح. سجّل الدخول الآن ببيانات المدير.",user:{username:user.username,display_name_ar:user.display_name_ar}},201);
 }
 if(req.method==="POST"&&path==="/v1/auth/login") return await login(req);
 const user=await authenticate(req);
 const method=req.method;
 if(method==="GET"){
  const readPermissionByPath={
   "/v1/dashboard/summary":"DASHBOARD_VIEW",
   "/v1/accounts":"ACCOUNTS_VIEW",
   "/v1/counterparties":"COUNTERPARTY_VIEW",
   "/v1/warehouses":"WAREHOUSE_VIEW",
   "/v1/items":"ITEM_VIEW",
   "/v1/shipments":"SHIPMENT_VIEW",
   "/v1/purchases":"PURCHASE_VIEW",
   "/v1/sales":"SALES_VIEW",
   "/v1/transport":"TRANSPORT_VIEW",
   "/v1/cash-accounts":"CASH_ACCOUNT_VIEW",
   "/v1/cash-vouchers":"CASH_VOUCHER_VIEW",
   "/v1/packaging":"PACKAGING_VIEW",
   "/v1/stock/by-warehouse":"INVENTORY_VIEW",
   "/v1/advances":"ADVANCE_VIEW",
   "/v1/expenses":"EXPENSE_VIEW",
   "/v1/backup-runs":"BACKUP_VIEW",
   "/v1/journals":"JOURNAL_VIEW",
   "/v1/reports/trial-balance":"REPORT_VIEW"
  };
  let readPermission=readPermissionByPath[path]||null;
  if(path.startsWith("/v1/items/")&&path.endsWith("/stock-variants"))readPermission="ITEM_VIEW";
  if(readPermission)permission(user,readPermission);
 }
 const q=url.searchParams.get("q")||"";
 if(method==="GET"&&path==="/v1/me") return json({id:user.id,username:user.username,display_name_ar:user.display_name_ar});
 if(method==="GET"&&path==="/v1/accounts") return json({data:await query("SELECT id,code,name_ar,parent_id,level_no,account_class,normal_side,statement_group,is_postable,is_active,is_control,currency_code FROM accounts WHERE is_active=true ORDER BY code")});
 if(method==="GET"&&path==="/v1/counterparties") return json({data:await query("SELECT id,party_code,name_ar,party_type,phone,address,control_account_id,is_active FROM counterparties WHERE is_active=true ORDER BY name_ar")});
 if(method==="GET"&&path==="/v1/warehouses") return json({data:await query("SELECT id,code,name_ar,location,manager_name,is_active FROM warehouses WHERE is_active=true ORDER BY code")});
 if(method==="POST"&&path==="/v1/warehouses"){
  permission(user,"WAREHOUSE_CREATE");const b=await bodyOf(req);if(!b.code||!b.name_ar)return fail("رمز واسم المستودع مطلوبان");
  const r=await query("INSERT INTO warehouses(code,name_ar,location,manager_name) VALUES($1,$2,$3,$4) RETURNING *",[b.code,b.name_ar,b.location||null,b.manager_name||null]);await audit(user.id,"CREATE","WAREHOUSE",r[0].id,{code:b.code,name_ar:b.name_ar});return json(r[0],201);
 }
 if(method==="GET"&&path==="/v1/items") return json({data:await query("SELECT i.id,i.sku,i.name_ar,i.base_unit_code,i.unit_family,i.default_purchase_unit_code,i.default_sales_unit_code,i.barcode,i.description,i.manufacturer,c.name_ar AS category_name,i.inventory_account_id,i.vessel_inventory_account_id,i.cogs_account_id,i.revenue_account_id,i.is_active FROM items i LEFT JOIN item_categories c ON c.id=i.category_id WHERE i.is_active=true AND ($1='' OR i.sku ILIKE '%'||$1||'%' OR i.name_ar ILIKE '%'||$1||'%' OR COALESCE(i.barcode,'') ILIKE '%'||$1||'%') ORDER BY i.name_ar LIMIT 500",[q])});
 if(method==="POST"&&path==="/v1/items"){
  permission(user,"ITEM_CREATE");const b=await bodyOf(req);if(!b.sku||!b.name_ar||!b.base_unit_code||!b.inventory_account_id||!b.cogs_account_id||!b.revenue_account_id)return fail("بيانات المادة وحساباتها ووحدة الأساس مطلوبة");
  const r=await query("INSERT INTO items(sku,name_ar,base_unit_code,unit_family,default_purchase_unit_code,default_sales_unit_code,category_id,barcode,description,manufacturer,inventory_account_id,vessel_inventory_account_id,cogs_account_id,revenue_account_id) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) RETURNING *",[b.sku,b.name_ar,b.base_unit_code,b.unit_family||"MASS",b.default_purchase_unit_code||b.base_unit_code,b.default_sales_unit_code||b.base_unit_code,b.category_id||null,b.barcode||null,b.description||null,b.manufacturer||null,b.inventory_account_id,b.vessel_inventory_account_id||null,b.cogs_account_id,b.revenue_account_id]);await audit(user.id,"CREATE","ITEM",r[0].id,{sku:b.sku,name_ar:b.name_ar});return json(r[0],201);
 }
 const variantMatch=path.match(/^\/v1\/items\/([^/]+)\/stock-variants$/);
 if(method==="GET"&&variantMatch) return json({data:await query("SELECT id,item_id,variant_code,variant_name_ar,presentation_type,package_weight_kg,is_default,is_active FROM item_stock_variants WHERE item_id=$1 AND is_active=true ORDER BY is_default DESC,variant_name_ar",[variantMatch[1]])});
 if(method==="POST"&&variantMatch){
  permission(user,"PACKAGING_CREATE");const b=await bodyOf(req);if(!b.variant_code||!b.variant_name_ar||b.presentation_type!=="PACKAGED"||!Number(b.package_weight_kg))return fail("رمز وشكل التعبئة ووزن العبوة مطلوبان");
  const r=await query("INSERT INTO item_stock_variants(item_id,variant_code,variant_name_ar,presentation_type,package_weight_kg,is_default) VALUES($1,$2,$3,'PACKAGED',$4,false) RETURNING *",[variantMatch[1],b.variant_code,b.variant_name_ar,Number(b.package_weight_kg)]);await audit(user.id,"CREATE","STOCK_VARIANT",r[0].id,{item_id:variantMatch[1],variant_code:b.variant_code});return json(r[0],201);
 }
 if(method==="GET"&&path==="/v1/shipments"){
  const direction=url.searchParams.get("direction");
  return json({data:await query("SELECT s.*,sp.name_ar AS supplier_name,cu.name_ar AS customer_name FROM shipments s LEFT JOIN counterparties sp ON sp.id=s.supplier_id LEFT JOIN counterparties cu ON cu.id=s.customer_id WHERE ($1::text IS NULL OR s.direction=$1) AND ($2='' OR s.shipment_no ILIKE '%'||$2||'%' OR s.display_name ILIKE '%'||$2||'%' OR COALESCE(s.customs_declaration_no,'') ILIKE '%'||$2||'%' OR COALESCE(s.declared_quantity_tonnes::text,'') ILIKE '%'||$2||'%') ORDER BY s.shipment_date DESC,s.created_at DESC LIMIT 500",[direction,q])});
 }
 if(method==="POST"&&path==="/v1/shipments"){
  permission(user,"SHIPMENT_CREATE");const b=await bodyOf(req);if(!b.shipment_no||!b.display_name||!b.direction||!b.shipment_date||!b.currency_code||!b.exchange_rate)return fail("رقم الشحنة واسمها واتجاهها وتاريخها وعملتها وسعر الصرف مطلوبة");
  const r=await query("INSERT INTO shipments(shipment_no,display_name,direction,shipment_date,currency_code,exchange_rate,supplier_id,customer_id,vessel_name,port_name,customs_declaration_no,declared_quantity_tonnes,created_by) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13) RETURNING *",[b.shipment_no,b.display_name,b.direction,b.shipment_date,b.currency_code,b.exchange_rate,b.supplier_id||null,b.customer_id||null,b.vessel_name||null,b.port_name||null,b.customs_declaration_no||null,n(b.declared_quantity_tonnes),user.id]);await audit(user.id,"CREATE","SHIPMENT",r[0].id,{shipment_no:b.shipment_no});return json(r[0],201);
 }

 if(method==="POST"&&path==="/v1/purchases"){
  permission(user,"PURCHASE_CREATE");const b=await bodyOf(req);
  if(!b.document_no||!b.document_date||!b.supplier_id||!b.warehouse_id||!b.currency_code||!b.exchange_rate||!Array.isArray(b.lines)||!b.lines.length)return fail("بيانات فاتورة الشراء والمستودع وبنود المواد مطلوبة");
  const totalsCurrency=Number(b.subtotal_currency??b.lines.reduce((a,x)=>a+Number(x.line_total_currency||0),0));
  const totalsUsd=Number(b.subtotal_usd??b.lines.reduce((a,x)=>a+Number(x.line_total_usd||0),0));
  const doc=await db.begin(async tx=>{
   const rows=await tx.unsafe("INSERT INTO purchase_documents(document_no,document_date,supplier_id,shipment_id,warehouse_id,currency_code,exchange_rate,status,subtotal_currency,subtotal_usd,created_by,notes) VALUES($1,$2,$3,$4,$5,$6,$7,'DRAFT',$8,$9,$10,$11) RETURNING *",[b.document_no,b.document_date,b.supplier_id,b.shipment_id||null,b.warehouse_id,b.currency_code,b.exchange_rate,totalsCurrency,totalsUsd,user.id,b.notes||null]);
   for(const line of b.lines)await tx.unsafe("INSERT INTO purchase_lines(document_id,item_id,quantity,entered_quantity,entered_unit_code,unit_price_currency,line_total_currency,line_total_usd) VALUES($1,$2,$3,$4,$5,$6,$7,$8)",[rows[0].id,line.item_id,line.quantity,line.entered_quantity,line.entered_unit_code,line.unit_price_currency,line.line_total_currency,line.line_total_usd]);
   return rows[0];
  });
  await audit(user.id,"CREATE","PURCHASE",doc.id,{document_no:b.document_no,lines:b.lines.length});return json(doc,201);
 }
 if(method==="GET"&&path==="/v1/purchases") return json({data:await query("SELECT d.*,p.name_ar AS supplier_name,w.name_ar AS warehouse_name FROM purchase_documents d JOIN counterparties p ON p.id=d.supplier_id LEFT JOIN warehouses w ON w.id=d.warehouse_id ORDER BY d.document_date DESC,d.created_at DESC LIMIT 500")});

 if(method==="POST"&&path==="/v1/sales"){
  permission(user,"SALES_CREATE");const b=await bodyOf(req);
  if(!b.document_no||!b.document_date||!b.customer_id||!b.sale_channel||!b.currency_code||!b.exchange_rate||!Array.isArray(b.lines)||!b.lines.length)return fail("بيانات فاتورة البيع وبنود المواد مطلوبة");
  if(b.sale_channel==="WAREHOUSE"&&!b.warehouse_id)return fail("حدد مستودع الصرف");
  if(b.sale_channel==="VESSEL"&&!b.shipment_id)return fail("حدد الشحنة التي ستباع من ظهرها");
  const totalsCurrency=Number(b.subtotal_currency??b.lines.reduce((a,x)=>a+Number(x.line_total_currency||0),0));
  const totalsUsd=Number(b.subtotal_usd??b.lines.reduce((a,x)=>a+Number(x.line_total_usd||0),0));
  const doc=await db.begin(async tx=>{
   const rows=await tx.unsafe("INSERT INTO sales_documents(document_no,document_date,customer_id,shipment_id,sale_channel,warehouse_id,currency_code,exchange_rate,status,subtotal_currency,subtotal_usd,created_by,notes) VALUES($1,$2,$3,$4,$5,$6,$7,$8,'DRAFT',$9,$10,$11,$12) RETURNING *",[b.document_no,b.document_date,b.customer_id,b.shipment_id||null,b.sale_channel,b.warehouse_id||null,b.currency_code,b.exchange_rate,totalsCurrency,totalsUsd,user.id,b.notes||null]);
   for(const line of b.lines)await tx.unsafe("INSERT INTO sales_lines(document_id,item_id,shipment_item_id,quantity,entered_quantity,entered_unit_code,unit_price_currency,line_total_currency,line_total_usd,cost_of_goods_usd,stock_variant_id) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,0,$10)",[rows[0].id,line.item_id,line.shipment_item_id||null,line.quantity,line.entered_quantity,line.entered_unit_code,line.unit_price_currency,line.line_total_currency,line.line_total_usd,line.stock_variant_id||null]);
   return rows[0];
  });
  await audit(user.id,"CREATE","SALE",doc.id,{document_no:b.document_no,lines:b.lines.length});return json(doc,201);
 }
 if(method==="GET"&&path==="/v1/sales") return json({data:await query("SELECT d.*,p.name_ar AS customer_name,w.name_ar AS warehouse_name FROM sales_documents d JOIN counterparties p ON p.id=d.customer_id LEFT JOIN warehouses w ON w.id=d.warehouse_id ORDER BY d.document_date DESC,d.created_at DESC LIMIT 500")});
 if(method==="GET"&&path==="/v1/transport") return json({data:await query("SELECT t.*,c.name_ar AS carrier_name,w.name_ar AS warehouse_name FROM transport_trips t LEFT JOIN counterparties c ON c.id=t.carrier_id LEFT JOIN warehouses w ON w.id=t.destination_warehouse_id ORDER BY t.trip_date DESC,t.trip_no DESC LIMIT 500")});
 if(method==="GET"&&path==="/v1/cash-accounts") return json({data:await query("SELECT ca.id,ca.code,ca.name_ar,ca.currency_code,ca.channel,ca.is_active,COALESCE(sum(jl.debit_usd-jl.credit_usd) FILTER(WHERE je.status='POSTED'),0)::numeric(20,2) AS balance_usd FROM cash_accounts ca LEFT JOIN journal_lines jl ON jl.account_id=ca.account_id LEFT JOIN journal_entries je ON je.id=jl.journal_entry_id GROUP BY ca.id ORDER BY ca.code")});
 if(method==="GET"&&path==="/v1/cash-vouchers") return json({data:await query("SELECT v.*,c.name_ar AS cash_account_name,p.name_ar AS party_name FROM cash_vouchers v JOIN cash_accounts c ON c.id=v.cash_account_id LEFT JOIN counterparties p ON p.id=v.party_id ORDER BY v.voucher_date DESC,v.voucher_no DESC LIMIT 500")});
 if(method==="POST"&&path==="/v1/cash-vouchers"){
  const b=await bodyOf(req);permission(user,b.voucher_type==="RECEIPT"?"CASH_RECEIPT_CREATE":"CASH_PAYMENT_CREATE");
  if(!b.voucher_no||!["RECEIPT","PAYMENT"].includes(b.voucher_type)||!b.voucher_date||!b.cash_account_id||!b.currency_code||!b.exchange_rate||!Array.isArray(b.lines)||!b.lines.length)return fail("بيانات سند القبض أو الدفع والحسابات مطلوبة");
  const r=await query("SELECT eastern_post_cash_voucher($1,$2,$3,$4,$5,$6,$7::jsonb,$8,$9,$10) AS voucher_id",[b.voucher_no,b.voucher_type,b.voucher_date,b.cash_account_id,b.currency_code,b.exchange_rate,JSON.stringify(b.lines),b.party_id||null,b.description||"سند نقدي",user.id]);await audit(user.id,"POST","CASH_VOUCHER",r[0].voucher_id,{voucher_no:b.voucher_no,voucher_type:b.voucher_type});return json({voucher_id:r[0].voucher_id,status:"POSTED"},201);
 }
 if(method==="GET"&&path==="/v1/packaging") return json({data:await query("SELECT p.*,i.name_ar AS item_name_ar,sv.variant_name_ar AS source_variant_name,tv.variant_name_ar AS target_variant_name,sw.name_ar AS source_warehouse_name,dw.name_ar AS destination_warehouse_name FROM packaging_operations p JOIN items i ON i.id=p.item_id JOIN item_stock_variants sv ON sv.id=p.source_variant_id JOIN item_stock_variants tv ON tv.id=p.target_variant_id JOIN warehouses sw ON sw.id=p.source_warehouse_id JOIN warehouses dw ON dw.id=p.destination_warehouse_id ORDER BY p.operation_date DESC,p.created_at DESC LIMIT 500")});
 if(method==="POST"&&path==="/v1/packaging"){
  permission(user,"PACKAGING_CREATE");const b=await bodyOf(req);if(!b.operation_no||!b.operation_date||!b.item_id||!b.source_variant_id||!b.target_variant_id||!b.source_warehouse_id||!b.destination_warehouse_id||!b.quantity||!b.unit_code||!Array.isArray(b.costs))return fail("بيانات سند التغليف والمستودعين والكمية والتكاليف مطلوبة");
  const r=await query("SELECT eastern_post_packaging_operation($1,$2,$3,$4,$5,$6,$7,$8,$9,$10::jsonb,$11,$12) AS operation_id",[b.operation_no,b.operation_date,b.item_id,b.source_variant_id,b.target_variant_id,b.source_warehouse_id,b.destination_warehouse_id,b.quantity,b.unit_code,JSON.stringify(b.costs),user.id,b.notes||null]);await audit(user.id,"POST","PACKAGING",r[0].operation_id,{operation_no:b.operation_no,quantity:b.quantity});return json({operation_id:r[0].operation_id,status:"POSTED"},201);
 }
 if(method==="GET"&&path==="/v1/stock/by-warehouse") return json({data:await query("SELECT * FROM eastern_stock_by_warehouse ORDER BY warehouse_name,item_name_ar,variant_code")});
 if(method==="GET"&&path==="/v1/advances") return json({data:await query("SELECT a.*,p.name_ar AS party_name,c.name_ar AS cash_account_name FROM advances a JOIN counterparties p ON p.id=a.party_id JOIN cash_accounts c ON c.id=a.cash_account_id ORDER BY a.advance_date DESC,a.advance_no DESC LIMIT 500")});
 if(method==="GET"&&path==="/v1/expenses") return json({data:await query("SELECT e.*,a.name_ar AS expense_account_name,c.name_ar AS cash_account_name,p.name_ar AS party_name FROM expense_documents e JOIN accounts a ON a.id=e.expense_account_id JOIN cash_accounts c ON c.id=e.paid_from_cash_account_id LEFT JOIN counterparties p ON p.id=e.party_id ORDER BY e.expense_date DESC,e.expense_no DESC LIMIT 500")});
 if(method==="GET"&&path==="/v1/backup-runs") return json({data:await query("SELECT id,started_at,completed_at,destination,encrypted,status,checksum_sha256,object_reference FROM backup_runs ORDER BY started_at DESC LIMIT 100")});
 if(method==="GET"&&path==="/v1/journals") return json({data:await query("SELECT id,entry_no,entry_date,source_type,description,status,posted_at FROM journal_entries ORDER BY entry_date DESC,entry_no DESC LIMIT 500")});
 if(method==="GET"&&path==="/v1/dashboard/summary"){
  const r=await query("SELECT (SELECT count(*) FROM shipments WHERE status NOT IN ('CLOSED','CANCELLED'))::int AS active_shipments,(SELECT count(*) FROM cash_accounts WHERE is_active=true)::int AS active_cash_accounts,(SELECT count(*) FROM items WHERE is_active=true)::int AS active_items,(SELECT count(*) FROM warehouses WHERE is_active=true)::int AS active_warehouses,(SELECT count(*) FROM sales_documents WHERE status='POSTED')::int AS posted_sales,(SELECT COALESCE(sum(inventory_value_usd),0) FROM eastern_stock_by_warehouse)::numeric(20,2) AS stock_value_usd,(SELECT COALESCE(sum(CASE WHEN a.account_class='REVENUE' THEN jl.credit_usd-jl.debit_usd ELSE 0 END),0)-COALESCE(sum(CASE WHEN a.account_class='COGS' THEN jl.debit_usd-jl.credit_usd ELSE 0 END),0)-COALESCE(sum(CASE WHEN a.account_class='EXPENSE' THEN jl.debit_usd-jl.credit_usd ELSE 0 END),0) FROM journal_lines jl JOIN journal_entries je ON je.id=jl.journal_entry_id AND je.status='POSTED' JOIN accounts a ON a.id=jl.account_id)::numeric(20,2) AS net_profit_usd");
  return json(r[0]);
 }
 if(method==="GET"&&path==="/v1/reports/trial-balance"){
  const from=url.searchParams.get("from")||"1900-01-01",to=url.searchParams.get("to")||"2999-12-31";
  return json({data:await query("SELECT a.id,a.code,a.name_ar,a.account_class,a.normal_side,COALESCE(sum(jl.debit_usd) FILTER(WHERE je.id IS NOT NULL),0)::numeric(20,2) debit_usd,COALESCE(sum(jl.credit_usd) FILTER(WHERE je.id IS NOT NULL),0)::numeric(20,2) credit_usd,(COALESCE(sum(jl.debit_usd) FILTER(WHERE je.id IS NOT NULL),0)-COALESCE(sum(jl.credit_usd) FILTER(WHERE je.id IS NOT NULL),0))::numeric(20,2) balance_usd FROM accounts a LEFT JOIN journal_lines jl ON jl.account_id=a.id LEFT JOIN journal_entries je ON je.id=jl.journal_entry_id AND je.status='POSTED' AND je.entry_date BETWEEN $1 AND $2 WHERE a.is_active=true GROUP BY a.id ORDER BY a.code",[from,to])});
 }
 if(method==="POST"&&path==="/v1/shipments"){
  // already handled above
 }
 if(method==="POST"&&path==="/v1/inventory/transfers"){
  permission(user,"INVENTORY_TRANSFER");const b=await bodyOf(req);
  const r=await query("SELECT eastern_transfer_stock($1,$2,$3,$4,$5,$6,$7,$8) AS transfer_id",[b.transfer_no,b.transfer_date,b.item_id,b.from_warehouse_id,b.to_warehouse_id,b.quantity,b.unit_code,b.notes||null]);return json({transfer_id:r[0].transfer_id},201);
 }
 if(method==="POST"&&path==="/v1/inventory/transfers/variant"){
  permission(user,"INVENTORY_TRANSFER");const b=await bodyOf(req);if(!b.stock_variant_id)return fail("حدد شكل المخزون المطلوب نقله");
  const r=await query("SELECT eastern_transfer_stock_variant($1,$2,$3,$4,$5,$6,$7,$8,$9) AS transfer_id",[b.transfer_no,b.transfer_date,b.item_id,b.stock_variant_id,b.from_warehouse_id,b.to_warehouse_id,b.quantity,b.unit_code,b.notes||null]);return json({transfer_id:r[0].transfer_id},201);
 }
 const allocate=path.match(/^\/v1\/shipments\/([^/]+)\/allocate-costs$/);
 if(method==="POST"&&allocate){permission(user,"SHIPMENT_COST_ALLOCATE");const b=await bodyOf(req);if(!b.cost_id||!["VALUE","QUANTITY"].includes(b.basis))return fail("معرف التكلفة وأساس توزيع صحيح مطلوبان");const r=await query("SELECT eastern_allocate_shipment_cost($1,$2) AS allocated_total_usd",[b.cost_id,b.basis]);return json({allocated_total_usd:r[0].allocated_total_usd});}
 const purchasePost=path.match(/^\/v1\/purchases\/([^/]+)\/post$/);
 if(method==="POST"&&purchasePost){permission(user,"PURCHASE_POST");const r=await query("SELECT eastern_post_purchase_document($1,$2) AS journal_entry_id",[purchasePost[1],user.id]);return json({status:"POSTED",journal_entry_id:r[0].journal_entry_id});}
 const salesPost=path.match(/^\/v1\/sales\/([^/]+)\/post$/);
 if(method==="POST"&&salesPost){permission(user,"SALES_POST");const r=await query("SELECT eastern_post_warehouse_sale($1,$2) AS journal_entry_id",[salesPost[1],user.id]);return json({status:"POSTED",journal_entry_id:r[0].journal_entry_id});}
 const vesselPost=path.match(/^\/v1\/sales\/([^/]+)\/post-vessel$/);
 if(method==="POST"&&vesselPost){permission(user,"SALES_POST");const r=await query("SELECT eastern_post_vessel_sale($1,$2) AS journal_entry_id",[vesselPost[1],user.id]);return json({status:"POSTED",journal_entry_id:r[0].journal_entry_id});}
 if(method==="POST"&&path==="/v1/admin/reset-operational-data"){
  permission(user,"RESET_OPERATIONAL_DATA");const b=await bodyOf(req);if(!b.backup_run_id||b.confirmation!=="تصفير جميع الحركات"||!b.reason)return fail("يلزم رقم نسخة احتياطية وعبارة التأكيد والسبب");
  const r=await query("SELECT eastern_reset_operational_data($1,$2,$3,$4) AS result",[user.id,b.backup_run_id,b.confirmation,b.reason]);return json(r[0].result);
 }
 return fail("المسار المطلوب غير موجود",404,"NOT_FOUND");
}
Deno.serve(async req=>{
 try{return await handle(req);}
 catch(error){
  console.error("Eastern API error",error);
  if(error.code==="23505")return fail("يوجد سجل بنفس الرقم أو الرمز",409,"DUPLICATE");
  if(["23503","23514","P0001","22P02"].includes(error.code))return fail(error.message,422,"VALIDATION");
  return fail(error.status===401?"يلزم تسجيل الدخول":error.status===403?"لا تملك صلاحية تنفيذ هذه العملية":"حدث خطأ داخلي",error.status||500,"SERVER_ERROR");
 }
});
