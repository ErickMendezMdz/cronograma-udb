// Real Auth + PostgREST, únicamente en un clúster aislado con usuarios ficticios.
import assert from "node:assert/strict";
import { createHmac, randomBytes } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const [phase, scratch] = process.argv.slice(2);
assert.match(scratch, /^\/tmp\/dot-auth-probe\.[A-Za-z0-9]+$/);
const { authUrl, restUrl, jwtSecret } = JSON.parse(readFileSync(join(scratch, "config.json"), "utf8"));
for (const url of [authUrl, restUrl]) assert.match(url, /^http:\/\/127\.0\.0\.1:\d+$/);
const path = join(scratch, "sessions.json");
function sign(role) {
  const header = Buffer.from(JSON.stringify({ alg: "HS256", typ: "JWT" })).toString("base64url");
  const payload = Buffer.from(JSON.stringify({ role, exp: Math.floor(Date.now()/1000)+3600 })).toString("base64url");
  const content = `${header}.${payload}`;
  return `${content}.${createHmac("sha256",jwtSecret).update(content).digest("base64url")}`;
}
async function call(url, token, body, method = body === undefined ? "GET" : "POST") {
  const response = await fetch(url, { method, headers: { "Content-Type": "application/json", ...(token ? { Authorization: `Bearer ${token}` } : {}) }, ...(body===undefined ? {} : {body:JSON.stringify(body)}) });
  const raw = await response.text();
  let data; try { data=JSON.parse(raw); } catch { data=null; }
  return { status:response.status, data };
}
function success(response, label) {
  assert.ok(response.status >= 200 && response.status < 300, `${label}: HTTP ${response.status} ${response.data?.code ?? response.data?.error_code ?? ""}`);
  return response.data;
}
const rpc=(name,token,body={})=>call(`${restUrl}/rpc/${name}`,token,body);
function denied(response,label) { assert.equal(response.status,403,`${label}: HTTP ${response.status}`); }
function role(session) { return JSON.parse(Buffer.from(session.access_token.split(".")[1],"base64url").toString("utf8")).role; }
const save=(data)=>writeFileSync(path,JSON.stringify(data),{mode:0o600});
if(phase==="create") {
 const accounts={};
 for(const label of ["dot","erick","other"]) {
  const email=`${label}-probe@example.com`; const password=randomBytes(24).toString("hex");
  const response=success(await call(`${authUrl}/admin/users`,sign("service_role"),{email,password,email_confirm:true}),`Crear ${label}`);
  accounts[label]={email,password,id:response.id};
 }
 save(accounts); console.log("Tres cuentas ficticias independientes creadas en Auth.");
} else if(phase==="login") {
 const accounts=JSON.parse(readFileSync(path,"utf8"));
 for(const label of ["dot","erick","other"]) {
  const account=accounts[label];
  const session=success(await call(`${authUrl}/token?grant_type=password`,null,{email:account.email,password:account.password}),`Login ${label}`);
  assert.equal(role(session),label==="dot"?"dot_probe":"authenticated");
  // Guardar únicamente sesión, nunca contraseña. Próxima fase arranca en otro proceso.
  accounts[label]={id:account.id,access_token:session.access_token,refresh_token:session.refresh_token};
 }
 save(accounts);
 console.log("Login real: Dot recibe rol dot_probe; Erick conserva authenticated. Sesiones guardadas privadamente.");
} else if(phase==="resume") {
 const accounts=JSON.parse(readFileSync(path,"utf8"));
 const old=accounts.dot.refresh_token;
 const refreshed=success(await call(`${authUrl}/token?grant_type=refresh_token`,null,{refresh_token:old}),"Renovar Dot sin contraseña");
 assert.equal(role(refreshed),"dot_probe"); assert.ok(refreshed.refresh_token); assert.notEqual(refreshed.refresh_token,old);
 accounts.dot={id:accounts.dot.id,access_token:refreshed.access_token,refresh_token:refreshed.refresh_token}; save(accounts);
 const dot=accounts.dot.access_token, owner=accounts.erick.access_token, other=accounts.other.access_token;
 const rows=success(await rpc("dot_probe_obligations",dot),"Consultar obligación ficticia");
 assert.equal(rows.length,1); assert.equal(rows[0].pending_cents,5000);
 const payload={p_reference:"FICTICIO-001",p_obligation_id:rows[0].obligation_id,p_amount_cents:2500};
 const draft=success(await rpc("dot_probe_submit",dot,payload),"Preparar propuesta"); assert.equal(draft.status,"pending");
 assert.deepEqual(success(await rpc("dot_probe_submit",dot,payload),"Reintentar propuesta"),draft);
 assert.equal((await rpc("dot_probe_submit",dot,{...payload,p_amount_cents:2600})).status,400);
 denied(await rpc("dot_probe_owner_approve",dot,{p_proposal_id:draft.proposal_id}),"Dot no aprueba");
 denied(await rpc("dot_probe_owner_list",dot),"Dot no accede a lista del propietario");
 denied(await rpc("dot_probe_owner_approve",other,{p_proposal_id:draft.proposal_id}),"Otro usuario no aprueba");
 assert.deepEqual(success(await rpc("dot_probe_owner_list",other),"Lista de otro usuario"),[]);
 // Comprobación de las RPC y tablas actuales, instaladas exclusivamente en el clúster ficticio.
 denied(await call(`${restUrl}/reminder_shared_cases?select=id`,dot),"Dot no consulta tablas financieras");
 denied(await call(`${restUrl}/reminder_payment_receipts`,dot,{owner_id:accounts.dot.id}),"Dot no crea recepciones directas");
 const uuid="00000000-0000-4000-8000-000000000001";
 denied(await rpc("reminder_confirm_receipt",dot,{p_owner_id:accounts.dot.id,p_operation_id:uuid,p_account_id:uuid,p_payer_name:"Ficticio",p_amount:1,p_received_at:"2020-01-01",p_notes:"",p_targets:[],p_expected_preview:{}}),"Dot no ejecuta confirmación financiera");
 denied(await rpc("reminder_create_payment",dot,{p_owner_id:accounts.dot.id,p_operation_id:uuid,p_case_id:uuid,p_participant_id:uuid,p_amount:1,p_paid_at:"2020-01-01",p_method:"Ficticio",p_route:"account",p_account_id:uuid,p_card_id:null,p_notes:""}),"Dot no crea aporte tradicional");
 // La aprobación es exclusivamente un cambio de estado ficticio, sin tocar finanzas.
 const pending=success(await rpc("dot_probe_owner_list",owner),"Erick ve borrador"); assert.equal(pending.length,1); assert.equal(pending[0].status,"pending");
 assert.equal(success(await rpc("dot_probe_owner_approve",owner,{p_proposal_id:draft.proposal_id}),"Erick aprueba borrador").status,"approved");
 assert.equal(success(await rpc("dot_probe_submit",dot,payload),"Reintento después de aprobar").status,"approved");
 console.log("Sesión recuperada en otro proceso y renovada sin contraseña; borrador idempotente, Dot/usuario ajeno bloqueados, Erick aprueba solo el borrador.");
} else if(phase==="disabled") {
 const accounts=JSON.parse(readFileSync(path,"utf8"));
 const dot=accounts.dot.access_token;
 denied(await rpc("dot_probe_obligations",dot),"Token anterior deshabilitado");
 const refreshed=success(await call(`${authUrl}/token?grant_type=refresh_token`,null,{refresh_token:accounts.dot.refresh_token}),"Renovar cuenta deshabilitada");
 assert.equal(role(refreshed),"dot_probe");
 denied(await rpc("dot_probe_obligations",refreshed.access_token),"Token nuevo deshabilitado");
 console.log("Revocación: el token anterior y el renovado quedan bloqueados sin volver a authenticated.");
} else throw new Error("Fase desconocida");
