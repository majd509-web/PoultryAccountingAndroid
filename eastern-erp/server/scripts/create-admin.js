import "dotenv/config";
import bcrypt from "bcryptjs";
import pg from "pg";
const {Pool}=pg;
const [username,displayName,password]=process.argv.slice(2);
if(!username||!displayName||!password||password.length<12){console.error("Usage: npm run create-admin -- <username> <Arabic name> <password-at-least-12-chars>");process.exit(2);}
const pool=new Pool({connectionString:process.env.DATABASE_URL,ssl:process.env.PGSSLMODE==="require"?{rejectUnauthorized:true}:undefined});
try{
 const hash=await bcrypt.hash(password,12);
 const {rows}=await pool.query("INSERT INTO users(username,display_name_ar,password_hash) VALUES($1,$2,$3) RETURNING id,username",[username,displayName,hash]);
 const {rows:roles}=await pool.query("INSERT INTO roles(role_name) VALUES('SYSTEM_ADMIN') ON CONFLICT(role_name) DO UPDATE SET role_name=EXCLUDED.role_name RETURNING id");
 const {rows:perms}=await pool.query("SELECT id FROM permissions");
 await pool.query("INSERT INTO user_roles(user_id,role_id) VALUES($1,$2) ON CONFLICT DO NOTHING",[rows[0].id,roles[0].id]);
 for(const p of perms) await pool.query("INSERT INTO role_permissions(role_id,permission_id) VALUES($1,$2) ON CONFLICT DO NOTHING",[roles[0].id,p.id]);
 console.log("Created administrator:",rows[0].username);
} finally {await pool.end();}
