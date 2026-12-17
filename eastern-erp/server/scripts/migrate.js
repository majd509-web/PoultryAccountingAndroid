import "dotenv/config";
import fs from "node:fs/promises";
import path from "node:path";
import pg from "pg";
const {Pool}=pg;
const pool=new Pool({connectionString:process.env.DATABASE_URL,ssl:process.env.PGSSLMODE==="require"?{rejectUnauthorized:true}:undefined});
const root=process.env.DATABASE_DIR || path.resolve(process.cwd(),"../database");
try {
  await pool.query("SELECT 1");
  await pool.query("DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF; IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF; IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF; END $$;");
  await pool.query("CREATE TABLE IF NOT EXISTS eastern_schema_migrations(version text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now(), sha256 text NOT NULL)");
  const schema=await fs.readFile(path.join(root,"schema.sql"),"utf8");
  const {rows:base}=await pool.query("SELECT version FROM eastern_schema_migrations WHERE version='001_schema'");
  if(!base.length){
    await pool.query(schema);
    await pool.query("INSERT INTO eastern_schema_migrations(version,sha256) VALUES('001_schema',encode(digest($1,'sha256'),'hex'))",[schema]);
    console.log("Applied 001_schema");
  }
  const dir=path.join(root,"migrations");
  const files=(await fs.readdir(dir)).filter(x=>/^\d+_.*\.sql$/.test(x)).sort();
  for(const file of files){
    const sql=await fs.readFile(path.join(dir,file),"utf8");
    const version=file.split("_")[0];
    const {rows}=await pool.query("SELECT version FROM eastern_schema_migrations WHERE version=$1",[version]);
    if(rows.length){console.log("Skip",file);continue;}
    await pool.query(sql);
    await pool.query("INSERT INTO eastern_schema_migrations(version,sha256) VALUES($1,encode(digest($2,'sha256'),'hex'))",[version,sql]);
    console.log("Applied",file);
  }
  const seedPath=path.join(root,"seeds","chart_of_accounts_template.sql");
  const seed=await fs.readFile(seedPath,"utf8");
  await pool.query(seed);
  console.log("Database migration and chart seed complete");
} catch(e){console.error(e);process.exitCode=1;}
finally{await pool.end();}
