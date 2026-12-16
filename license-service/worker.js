const ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
const enc = new TextEncoder();

function json(data, status=200) {
  return new Response(JSON.stringify(data), {status, headers: {"content-type":"application/json; charset=utf-8","access-control-allow-origin":"*","access-control-allow-methods":"GET,POST,OPTIONS","access-control-allow-headers":"content-type,authorization"}});
}
function b64u(bytes) {
  let s=""; for (const b of new Uint8Array(bytes)) s+=String.fromCharCode(b);
  return btoa(s).replace(/\+/g,"-").replace(/\//g,"_").replace(/=+$/,"");
}
async function sha(text) {
  return [...new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(text)))].map(x=>x.toString(16).padStart(2,"0")).join("");
}
function makeCode() {
  // Rejection sampling avoids modulo bias when mapping random bytes to 62 symbols.
  let out = "";
  const limit = 256 - (256 % ALPHABET.length);
  while (out.length < 12) {
    const bytes = crypto.getRandomValues(new Uint8Array(16));
    for (const b of bytes) {
      if (b < limit) out += ALPHABET[b % ALPHABET.length];
      if (out.length === 12) break;
    }
  }
  return out;
}
async function sign(payload, env) {
  if (!env.PRIVATE_KEY_PKCS8) throw new Error("Signing key is not configured");
  const raw=Uint8Array.from(atob(env.PRIVATE_KEY_PKCS8), c=>c.charCodeAt(0));
  const key=await crypto.subtle.importKey("pkcs8",raw,{name:"RSASSA-PKCS1-v1_5",hash:"SHA-256"},false,["sign"]);
  const body=b64u(enc.encode(JSON.stringify(payload)));
  const sig=await crypto.subtle.sign("RSASSA-PKCS1-v1_5",key,enc.encode(body));
  return body+"."+b64u(sig);
}
function authorized(req,env) {
  return !!env.ADMIN_SECRET && req.headers.get("authorization")==="Bearer "+env.ADMIN_SECRET;
}
export default {
 async fetch(req,env) {
  if(req.method==="OPTIONS") return new Response(null,{headers:{"access-control-allow-origin":"*","access-control-allow-methods":"GET,POST,OPTIONS","access-control-allow-headers":"content-type,authorization"}});
  const url=new URL(req.url), path=url.pathname;
  try {
   if(path==="/" && req.method==="GET") return new Response(ADMIN_HTML,{headers:{"content-type":"text/html; charset=utf-8"}});
   if(path==="/api/activate" && req.method==="POST") {
    const {code,deviceId,deviceName=""}=await req.json();
    if(typeof code!=="string"||typeof deviceId!=="string"||deviceId.length<8||deviceId.length>128) return json({ok:false,error:"بيانات غير صالحة"},400);
    const key="code:"+await sha(code.trim());
    const item=await env.LICENSES.get(key,"json");
    if(!item||item.revoked) return json({ok:false,error:"الكود غير صالح أو موقوف"},403);
    if(item.deviceId && item.deviceId!==deviceId) return json({ok:false,error:"هذا الكود مرتبط بجهاز آخر"},403);
    item.deviceId=deviceId; item.deviceName=String(deviceName).slice(0,80); item.activatedAt=item.activatedAt||new Date().toISOString();
    await env.LICENSES.put(key,JSON.stringify(item));
    const token=await sign({v:1,licenseId:item.id,deviceId,issuedAt:Date.now()},env);
    return json({ok:true,token});
   }
   if(path==="/api/status" && req.method==="POST") {
    const {licenseId,deviceId}=await req.json();
    if(typeof licenseId!=="string"||typeof deviceId!=="string") return json({ok:false,error:"بيانات غير صالحة"},400);
    const listed=await env.LICENSES.list({prefix:"code:",limit:1000});
    for(const k of listed.keys){
      const x=await env.LICENSES.get(k.name,"json");
      if(x&&x.id===licenseId){
        if(x.revoked||x.deviceId!==deviceId) return json({ok:false,active:false,error:"الترخيص موقوف أو غير مطابق"},403);
        return json({ok:true,active:true});
      }
    }
    return json({ok:false,active:false,error:"الترخيص غير موجود"},404);
   }
   if(path.startsWith("/api/admin/")) {
    if(!authorized(req,env)) return json({ok:false,error:"غير مصرح"},401);
    if(path==="/api/admin/issue" && req.method==="POST") {
      const body=await req.json().catch(()=>({}));
      const code=makeCode(), id=crypto.randomUUID();
      const item={id,codeHash:await sha(code),label:String(body.label||"").slice(0,80),createdAt:new Date().toISOString(),deviceId:null,deviceName:null,activatedAt:null,revoked:false};
      await env.LICENSES.put("code:"+item.codeHash,JSON.stringify(item));
      return json({ok:true,code,id});
    }
    if(path==="/api/admin/list" && req.method==="GET") {
      const listed=await env.LICENSES.list({prefix:"code:",limit:1000}), items=[];
      for(const k of listed.keys){const x=await env.LICENSES.get(k.name,"json");if(x)items.push({id:x.id,label:x.label,createdAt:x.createdAt,deviceId:x.deviceId,deviceName:x.deviceName,activatedAt:x.activatedAt,revoked:x.revoked});}
      return json({ok:true,items});
    }
    if(path==="/api/admin/reset-all" && req.method==="POST") {
      const names=[]; let cursor;
      do {
        const page=await env.LICENSES.list({prefix:"code:",limit:1000,cursor});
        for(const k of page.keys) names.push(k.name);
        cursor=page.list_complete?undefined:page.cursor;
      } while(cursor);
      for(const name of names) await env.LICENSES.delete(name);
      return json({ok:true,deleted:names.length});
    }
    if(path==="/api/admin/revoke" && req.method==="POST") {
      const {id}=await req.json(); const listed=await env.LICENSES.list({prefix:"code:",limit:1000});
      for(const k of listed.keys){const x=await env.LICENSES.get(k.name,"json");if(x&&x.id===id){x.revoked=true;x.revokedAt=new Date().toISOString();await env.LICENSES.put(k.name,JSON.stringify(x));return json({ok:true});}}
      return json({ok:false,error:"الجهاز أو الترخيص غير موجود"},404);
    }
   }
   return json({ok:false,error:"Not found"},404);
  } catch(e) { return json({ok:false,error:String(e.message||e)},500); }
 }
};
const ADMIN_HTML = `<!doctype html><html lang="ar" dir="rtl"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>إدارة تراخيص محاسبة المدبح</title><style>body{font-family:Arial;background:#f1f5f9;margin:0;padding:18px;color:#0f172a}.card{background:white;padding:16px;border-radius:12px;margin:12px auto;max-width:760px}input,button{padding:12px;border:1px solid #cbd5e1;border-radius:8px;margin:4px;font-size:16px}button{background:#065f46;color:white}table{width:100%;border-collapse:collapse}td,th{padding:8px;border-bottom:1px solid #ddd;text-align:right}.danger{background:#b91c1c}.code{font-size:22px;font-weight:bold;direction:ltr}</style><div class="card"><h2>إدارة تراخيص البرنامج</h2><p>أدخل مفتاح الإدارة الذي ستضبطه في إعدادات الخادم.</p><input id="secret" type="password" placeholder="مفتاح الإدارة"><button onclick="login()">دخول</button><p id="msg"></p></div><div class="card" id="panel" hidden><h3>إصدار كود لجهاز</h3><input id="label" placeholder="اسم العميل أو الجهاز"><button onclick="issue()">إصدار كود 12 خانة</button><p id="newcode" class="code"></p><h3>الأجهزة والتراخيص</h3><button onclick="load()">تحديث القائمة</button><button class="danger" onclick="resetAll()">تصفير جميع الأكواد والتراخيص</button><p style="color:#b91c1c">تحذير: هذا الإجراء يحذف جميع الأكواد والأجهزة المسجلة نهائياً.</p><div id="list"></div></div><script>let token="";async function api(path,method="GET",body){const controller=new AbortController();const timer=setTimeout(()=>controller.abort(),12000);try{let r=await fetch(path,{method,headers:{"authorization":"Bearer "+token,"content-type":"application/json"},body:body?JSON.stringify(body):undefined,signal:controller.signal});return await r.json()}finally{clearTimeout(timer)}}async function login(){const msg=document.getElementById("msg");token=document.getElementById("secret").value.trim();if(!token){msg.textContent="أدخل مفتاح الإدارة أولاً";return}msg.textContent="جار التحقق...";try{let x=await api("/api/admin/list");if(x.ok){document.getElementById("panel").hidden=false;msg.textContent="تم الدخول";render(x.items)}else msg.textContent=x.error||"فشل الدخول"}catch(e){msg.textContent=e.name==="AbortError"?"انتهت مهلة الاتصال. تحقق من اتصال الإنترنت وإعدادات الخادم.":"تعذر الاتصال: "+e.message}}async function issue(){let x=await api("/api/admin/issue","POST",{label:document.getElementById("label").value});document.getElementById("newcode").textContent=x.ok?x.code:x.error;if(x.ok)load()}async function load(){let x=await api("/api/admin/list");if(x.ok)render(x.items)}function render(a){const root=document.getElementById("list");const table=document.createElement("table");const head=document.createElement("tr");["الوصف","الجهاز","الحالة",""].forEach(v=>{const th=document.createElement("th");th.textContent=v;head.appendChild(th)});table.appendChild(head);a.forEach(x=>{const tr=document.createElement("tr");[x.label||"—",x.deviceName||"غير مفعل",x.revoked?"موقوف":x.deviceId?"مفعل":"بانتظار التفعيل"].forEach(v=>{const td=document.createElement("td");td.textContent=v;tr.appendChild(td)});const action=document.createElement("td");if(!x.revoked&&x.deviceId){const b=document.createElement("button");b.className="danger";b.textContent="إيقاف";b.addEventListener("click",()=>revoke(x.id));action.appendChild(b)}tr.appendChild(action);table.appendChild(tr)});root.replaceChildren(table)}function esc(s){return String(s).replace(/[&<>"]/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]))}async function resetAll(){const answer=prompt("هذا سيحذف كل الأكواد والتراخيص، بما فيها الأجهزة المفعّلة. اكتب DELETE ALL للتأكيد:");if(answer!=="DELETE ALL")return;const x=await api("/api/admin/reset-all","POST",{});if(x.ok){document.getElementById("newcode").textContent="تم حذف "+x.deleted+" ترخيصاً";load()}else alert(x.error||"فشل التصفير")}async function revoke(id){if(confirm("إيقاف هذا الترخيص؟")){await api("/api/admin/revoke","POST",{id});load()}}</script></html>`;
