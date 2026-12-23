// Real Auth + PostgREST, únicamente en un clúster aislado con usuarios ficticios.
import assert from "node:assert/strict";
import { createHmac, randomBytes } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const [phase, scratch] = process.argv.slice(2);
assert.match(scratch, /^\/tmp\/dot-integration\.[A-Za-z0-9]+$/);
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
 } else if(phase==="fixtures") {
 const {dot,erick,other}=JSON.parse(readFileSync(path,"utf8"));
 console.log(`insert into reminder_dot_private.identities(dot_id,owner_id) values ('${dot.id}','${erick.id}');
 insert into public.reminder_savings_accounts(id,owner_id,name) values ('00000000-0000-4000-8000-000000000001','${erick.id}','Cuenta ficticia'),('00000000-0000-4000-8000-000000000002','${other.id}','Ajena');
 insert into public.reminder_shared_cases(id,owner_id,title,case_type) values ('00000000-0000-4000-8000-000000000003','${erick.id}','Caso ficticio','shared');
 insert into public.reminder_case_participants(id,owner_id,case_id,name) values ('00000000-0000-4000-8000-000000000004','${erick.id}','00000000-0000-4000-8000-000000000003','Ana ficticia');
 insert into public.reminder_shared_purchases(id,owner_id,case_id,description,purchase_date,amount,first_opportunity,second_opportunity,first_installment_date) values ('00000000-0000-4000-8000-000000000005','${erick.id}','00000000-0000-4000-8000-000000000003','Compra ficticia','2026-01-01',100,'2026-01-01','2026-01-02','2026-01-01');
 insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount) values ('${erick.id}','00000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-000000000004',100);`);
} else if(phase==="login") {
 const accounts=JSON.parse(readFileSync(path,"utf8"));
 for(const label of ["dot","erick","other"]) {
  const account=accounts[label];
  const session=success(await call(`${authUrl}/token?grant_type=password`,null,{email:account.email,password:account.password}),`Login ${label}`);
  assert.equal(role(session),label==="dot"?"reminder_dot":"authenticated");
  // Guardar únicamente sesión, nunca contraseña. Próxima fase arranca en otro proceso.
  accounts[label]={id:account.id,access_token:session.access_token,refresh_token:session.refresh_token};
 }
 save(accounts);
 console.log("Login real: Dot recibe rol reminder_dot; Erick conserva authenticated. Sesiones guardadas privadamente.");
} else if(phase==="resume") {
 const accounts=JSON.parse(readFileSync(path,"utf8"));
 const old=accounts.dot.refresh_token;
 const refreshed=success(await call(`${authUrl}/token?grant_type=refresh_token`,null,{refresh_token:old}),"Renovar Dot sin contraseña");
 assert.equal(role(refreshed),"reminder_dot"); assert.ok(refreshed.refresh_token); assert.notEqual(refreshed.refresh_token,old);
 accounts.dot={id:accounts.dot.id,access_token:refreshed.access_token,refresh_token:refreshed.refresh_token}; save(accounts);
 const dot=accounts.dot.access_token, owner=accounts.erick.access_token, other=accounts.other.access_token;
 const snapshot=success(await rpc("reminder_dot_snapshot",dot),"Obligaciones restringidas");
 assert.equal(snapshot.cases.length,1); assert.equal(snapshot.accounts.length,1);
 const target={case_id:snapshot.cases[0].id,purchase_id:snapshot.purchases[0].id,participant_id:snapshot.participants[0].id,amount:25};
 const request={p_account_id:snapshot.accounts[0].id,p_payer_name:"Otra persona",p_amount:25,p_received_at:"2026-01-01",p_notes:"",p_targets:[target]};
 const payload={p_reference:"FICTICIO-001",p_email_message_id:"mensaje-1",...request};
 const draft=success(await rpc("reminder_dot_submit",dot,payload),"Borrador");
 assert.equal(draft.status,"pending");
 assert.deepEqual(success(await rpc("reminder_dot_submit",dot,payload),"Reintento"),draft);
 assert.equal((await rpc("reminder_dot_submit",dot,{...payload,p_amount:26})).status,409);
 denied(await rpc("reminder_dot_submit",dot,{...payload,p_reference:"AJENO",p_account_id:"00000000-0000-4000-8000-000000000002"}),"Cuenta ajena");
 denied(await call(`${restUrl}/reminder_shared_cases?select=id`,dot),"Tabla directa");
 denied(await rpc("reminder_dot_list",dot,{p_offset:0}),"Dot no revisa");
 denied(await rpc("reminder_dot_list",other,{p_offset:0}),"Otro propietario");
 const list=success(await rpc("reminder_dot_list",owner,{p_offset:0}),"Lista Erick");
 assert.equal(list.length,1);
 const before=success(await rpc("reminder_financial_snapshot",owner,{p_owner_id:accounts.erick.id}),"Saldo manual antes");
 assert.deepEqual(before.coverage,[]);
 assert.equal((await rpc("reminder_dot_review",owner,{p_proposal_id:draft.proposal_id,p_revision:0,p_payer_name:request.p_payer_name,p_amount:25,p_received_at:request.p_received_at,p_notes:"",p_targets:[target]})).status,409);
 const reviewArgs={p_proposal_id:draft.proposal_id,p_revision:1,p_payer_name:request.p_payer_name,p_amount:25,p_received_at:request.p_received_at,p_notes:"Editado",p_targets:[target]};
 const review=success(await rpc("reminder_dot_review",owner,reviewArgs),"Modificar y revisar");
 assert.equal(review.proposal.revision,2); assert.equal(review.preview.applied_cents,2500);
 const approval={p_proposal_id:draft.proposal_id,p_revision:2,p_expected_preview:review.preview,p_reviewed_duplicates:review.duplicates,p_distinct_deposit:false};
 denied(await rpc("reminder_dot_approve",dot,approval),"Dot no aprueba");
 denied(await rpc("reminder_dot_approve",other,approval),"Ajeno no aprueba");
 const manual={...request,p_amount:10,p_targets:[{...target,amount:10}]};
 const preview=success(await rpc("reminder_preview_receipt",owner,{p_owner_id:accounts.erick.id,...manual}),"Vista manual");
 const manualArgs={p_owner_id:accounts.erick.id,p_operation_id:"00000000-0000-4000-8000-000000000006",...manual,p_expected_preview:preview};
 denied(await rpc("reminder_confirm_receipt",dot,manualArgs),"Dot no confirma");
 assert.equal(success(await rpc("reminder_confirm_receipt",owner,manualArgs),"Confirmación manual").status,"confirmed");
 const stale=success(await rpc("reminder_dot_approve",owner,approval),"Confirmación desactualizada");
 assert.equal(stale.status,"review_required");
 const updated={...approval,p_expected_preview:stale.preview};
 const [one,two]=await Promise.all([rpc("reminder_dot_approve",owner,updated),rpc("reminder_dot_approve",owner,updated)]);
 const confirmed=success(one,"Aprobar"); assert.equal(confirmed.status,"confirmed");
 assert.equal(success(two,"Aprobar simultáneo").receipt_id,confirmed.receipt_id);
 assert.equal(success(await rpc("reminder_dot_submit",dot,payload),"Reintento aprobado").status,"approved");
 const again=success(await rpc("reminder_dot_snapshot",dot),"Saldos actualizados");
 assert.equal(again.financial.coverage[0].received_cents,3500);
 const linkedDraft=success(await rpc("reminder_dot_submit",dot,{...payload,p_reference:"FICTICIO-002"}),"Propuesta potencial duplicada");
 const linkedReview=success(await rpc("reminder_dot_review",owner,{...reviewArgs,p_proposal_id:linkedDraft.proposal_id,p_notes:""}),"Revisar coincidencia");
 assert.equal(linkedReview.duplicates.length,1); assert.equal(linkedReview.duplicates[0].linked,true);
 const blocked=success(await rpc("reminder_dot_approve",owner,{...approval,p_proposal_id:linkedDraft.proposal_id,p_revision:1,p_expected_preview:linkedReview.preview,p_reviewed_duplicates:linkedReview.duplicates}),"Bloqueo duplicado");
 assert.equal(blocked.status,"duplicate_review_required");
 assert.equal(success(await rpc("reminder_dot_reject",owner,{p_proposal_id:linkedDraft.proposal_id,p_revision:1,p_reason:"Depósito ya registrado"}),"Rechazar").status,"rejected");
 const manualLink=success(await rpc("reminder_dot_submit",dot,{...payload,...manual,p_reference:"FICTICIO-003"}),"Referencia de ingreso ya existente");
 const manualReview=success(await rpc("reminder_dot_review",owner,{...reviewArgs,p_proposal_id:manualLink.proposal_id,p_amount:10,p_targets:manual.p_targets,p_notes:""}),"Revisar vínculo");
 assert.equal(manualReview.duplicates.length,1);
 const link=success(await rpc("reminder_dot_link",owner,{p_proposal_id:manualLink.proposal_id,p_revision:1,p_kind:manualReview.duplicates[0].kind,p_movement_id:manualReview.duplicates[0].id}),"Vincular ingreso existente");
 assert.equal(link.status,"linked");
 const ownerSnapshot=success(await rpc("reminder_financial_snapshot",owner,{p_owner_id:accounts.erick.id}),"Lectura manual posterior");
 assert.equal(ownerSnapshot.coverage[0].received_cents,3500);
 console.log("Auth, borrador idempotente, edición, confirmación manual y de Dot, saldo vigente, concurrencia y rechazo verificados.");
} else if(phase==="disabled") {
 const accounts=JSON.parse(readFileSync(path,"utf8"));
 const dot=accounts.dot.access_token;
 denied(await rpc("reminder_dot_snapshot",dot),"Token anterior deshabilitado");
 const refreshed=success(await call(`${authUrl}/token?grant_type=refresh_token`,null,{refresh_token:accounts.dot.refresh_token}),"Renovar cuenta deshabilitada");
 assert.equal(role(refreshed),"reminder_dot");
 denied(await rpc("reminder_dot_snapshot",refreshed.access_token),"Token nuevo deshabilitado");
 console.log("Revocación: el token anterior y el renovado quedan bloqueados sin volver a authenticated.");
} else throw new Error("Fase desconocida");
