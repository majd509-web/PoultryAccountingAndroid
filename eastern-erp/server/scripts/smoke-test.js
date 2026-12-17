import "dotenv/config";
import pg from "pg";
const {Pool}=pg;
const pool=new Pool({connectionString:process.env.DATABASE_URL,ssl:process.env.PGSSLMODE==="require"?{rejectUnauthorized:true}:undefined});
const checks=[
 ["schema migration ledger","SELECT count(*)::int AS n FROM eastern_schema_migrations"],
 ["Arabic chart root accounts","SELECT count(*)::int AS n FROM accounts WHERE code IN ('1','2','3','4','5','6')"],
 ["base currencies","SELECT count(*)::int AS n FROM currencies WHERE code IN ('USD','SYP')"],
 ["unit conversion support","SELECT count(*)::int AS n FROM measurement_units"],
 ["warehouse stock view","SELECT count(*)::int AS n FROM information_schema.views WHERE table_name='eastern_stock_by_warehouse'"],
 ["reset permission","SELECT count(*)::int AS n FROM permissions WHERE permission_code='RESET_OPERATIONAL_DATA'"]
];
try{
 for(const [label,sql] of checks){
  const {rows}=await pool.query(sql);
  if(!rows[0].n) throw new Error("FAIL: "+label);
  console.log("PASS:",label,rows[0].n);
 }
 const {rows}=await pool.query("SELECT pg_get_functiondef('eastern_post_warehouse_sale(uuid,uuid)'::regprocedure) AS definition");
 if(!rows[0].definition.includes("POSTED")) throw new Error("Warehouse sale posting function missing expected guard");
 console.log("PASS: warehouse sale posting function is installed");
} finally {await pool.end();}
