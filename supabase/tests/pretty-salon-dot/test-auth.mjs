// Real Auth + PostgREST, únicamente en un clúster aislado con usuarios ficticios.
import assert from "node:assert/strict";
import { createHmac, randomBytes } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const [phase, scratch] = process.argv.slice(2);
assert.match(scratch, /^\/tmp\/salon-dot-integration\.[A-Za-z0-9]+$/);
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
 for(const label of ["dot","erick","other","team"]) {
  const email=`${label}-probe@example.com`; const password=randomBytes(24).toString("hex");
  const response=success(await call(`${authUrl}/admin/users`,sign("service_role"),{email,password,email_confirm:true}),`Crear ${label}`);
  accounts[label]={email,password,id:response.id};
 }
 save(accounts); console.log("Cuatro cuentas ficticias independientes creadas en Auth.");
 } else if(phase==="fixtures") {
 const {dot,erick,other,team}=JSON.parse(readFileSync(path,"utf8"));
 console.log(`insert into reminder_dot_private.identities(dot_id,owner_id) values ('${dot.id}','${erick.id}');
 insert into reminder_dot_private.salon_permissions(dot_id,active) values ('${dot.id}',true);
 insert into public.pretty_salon_team_members(email,role) values ('${erick.email}','owner'),('${team.email}','member');
 insert into public.pretty_salon_transactions(owner_id,kind,transaction_date,concept,category,amount,payment_method,status,contact)
 values ('${erick.id}','income',(date_trunc('month',now() at time zone 'America/El_Salvador')-interval '1 day')::date,'Saldo anterior ficticio','Servicios',12,'Efectivo','paid',''),
 ('${other.id}','income',(now() at time zone 'America/El_Salvador')::date,'Ingreso ajeno','Servicios',1000,'Credito','pending','Ajeno'),
 ('${team.id}','income',(now() at time zone 'America/El_Salvador')::date,'Pendiente ficticio','Servicios',40,'Credito','pending','Ana ficticia');
 insert into public.pretty_salon_settlements(owner_id,period_month,period_half,accounting_date,status)
 values ('${erick.id}',to_char(date_trunc('month',now() at time zone 'America/El_Salvador')-interval '1 day','YYYY-MM'),2,(date_trunc('month',now() at time zone 'America/El_Salvador')-interval '1 day')::date,'finalized');`);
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
 } else if(phase==="operations") {
 const accounts=JSON.parse(readFileSync(path,"utf8")); const dot=accounts.dot.access_token, owner=accounts.erick.access_token, other=accounts.other.access_token;
 const parts=new Intl.DateTimeFormat("en-US",{timeZone:"America/El_Salvador",year:"numeric",month:"2-digit",day:"2-digit"}).formatToParts(new Date());
 const part=(type)=>parts.find(p=>p.type===type).value;
 const date=part("year")+"-"+part("month")+"-"+part("day");
 const preview = request => rpc("pretty_salon_dot_preview",dot,{p_request:request});
 const execute = (operationId,request,plan) => rpc("pretty_salon_dot_register",dot,{p_operation_id:operationId,p_request:request,p_expected_preview:plan});
 const register=async request=>{
   const plan=success(await preview(request),"Vista previa "+request.kind);
   const id=crypto.randomUUID();
   const result=success(await execute(id,request,plan),"Registro "+request.kind);
   assert.equal(result.status,"registered");
   assert.deepEqual(success(await rpc("pretty_salon_dot_result",dot,{p_operation_id:id}),"Verificación"),result);
   return {id,plan,result};
 };
 denied(await call(restUrl+"/pretty_salon_transactions?select=id",dot),"Tabla directa");
 denied(await call(restUrl+"/pretty_salon_transactions",dot,{owner_id:accounts.erick.id}),"Escritura directa");
 denied(await rpc("delete_pretty_salon_settlement",dot,{p_settlement_id:crypto.randomUUID()}),"Eliminar cuadre");
 denied(await rpc("pretty_salon_dot_lookup",owner,{p_query:""}),"Propietario no usa RPC Dot");
 denied(await rpc("pretty_salon_dot_lookup",other,{p_query:""}),"Otro usuario");
 const existing=success(await rpc("pretty_salon_dot_lookup",dot,{p_query:"Ajeno"}),"Consulta aislada");
 assert.equal(existing.pending_income.length,0);
 const income={kind:"income",date,amount:100,concept:"Servicio ficticio",category:"Servicios",method:"Efectivo",status:"paid",contact:"",notes:""};
 const first=await register(income);
 assert.deepEqual(success(await execute(first.id,income,first.plan),"Reintento"),first.result);
 assert.equal((await execute(first.id,{...income,amount:101},first.plan)).status,409);
 const secondId=crypto.randomUUID();
 const [r1,r2]=await Promise.all([execute(secondId,income,first.plan),execute(secondId,income,first.plan)]);
 assert.equal(success(r1,"Venta legítima idéntica").movement_id,success(r2,"Reintento simultáneo").movement_id);
 assert.notEqual(r1.data.movement_id,first.result.movement_id);
 await register({...income,kind:"expense",amount:20,concept:"Insumos ficticios",category:"Insumos"});
 await register({...income,kind:"expense",amount:50,concept:"Gasto pendiente",category:"Insumos",method:"Tarjeta de credito",status:"pending"});
 await register({kind:"transfer",date,amount:30,from_method:"Efectivo",to_method:"Cuenta Banco",notes:""});
 await register({kind:"expense_payment",date,amount:15,method:"Cuenta Banco",notes:""});
 await register({kind:"expense_payment",date,amount:5,method:"Donacion",notes:""});
 assert.equal((await preview({kind:"expense_payment",date,amount:31,method:"Efectivo",notes:""})).status,409);
 await register({kind:"borrow",date,amount:10,method:"Efectivo",borrower:"Persona ficticia",notes:""});
 await register({kind:"repay",date,amount:4,method:"Efectivo",borrower:"Persona ficticia",notes:""});
 // El ingreso pendiente pertenece a otro miembro legítimo del salón, creado en el fixture.
 const lookup=success(await rpc("pretty_salon_dot_lookup",dot,{p_query:"Ana ficticia"}),"Buscar ingreso");
 assert.equal(lookup.pending_income.length,1); assert.equal(lookup.pending_expenses,30);
 const collect={kind:"collect",date,transaction_id:lookup.pending_income[0].id,method:"Cuenta Banco"};
 await register(collect);
 assert.equal((await preview(collect)).status,409);
 const prior=new Date(Date.UTC(Number(part("year")),Number(part("month"))-1,0)).toISOString().slice(0,10);
 assert.equal((await preview({...income,date:prior})).status,409);
 const oldPending=await call(restUrl+"/pretty_salon_transactions",owner,{owner_id:accounts.erick.id,kind:"income",transaction_date:prior,concept:"Pendiente cerrado",category:"Servicios",amount:1,payment_method:"Credito",status:"pending",contact:"Cerrada"});
 success(oldPending,"Ingreso pendiente de periodo cerrado");
 const oldLookup=success(await rpc("pretty_salon_dot_lookup",dot,{p_query:"Cerrada"}),"Buscar ingreso cerrado");
 assert.equal((await preview({...collect,transaction_id:oldLookup.pending_income[0].id})).status,409);
 assert.equal((await preview({...income,amount:1.001})).status,400);
 assert.equal((await preview({...income,owner_id:accounts.other.id})).status,400);
 assert.equal((await preview({...income,notes:"Cuadre ID: inventado."})).status,400);
 assert.equal((await preview({...income,category:"Inventada"})).status,400);
 assert.equal((await preview({...income,status:"paid",method:"Credito"})).status,400);
 const {register: loader}=await import("node:module");
 loader("../../../features/recordatorios/tests/typescript-loader.mjs",import.meta.url);
 const {buildCashBalances,normalizeTransactionRow,normalizeCashTransferRow,normalizeExpensePaymentRow,normalizeLoanMovementRow,allocateExpensePayments}=await import("../../../features/pretty-salon/utils.ts");
 const rows=async table=>success(await call(restUrl+"/"+table+"?owner_id=in.("+accounts.erick.id+","+accounts.team.id+")",owner),"Lectura manual "+table);
 const tx=(await rows("pretty_salon_transactions")).map(normalizeTransactionRow);
 const transfers=(await rows("pretty_salon_cash_transfers")).map(normalizeCashTransferRow);
 const payments=(await rows("pretty_salon_expense_payments")).map(normalizeExpensePaymentRow);
 const loans=(await rows("pretty_salon_loan_movements")).map(normalizeLoanMovementRow);
 const balances=buildCashBalances(date.slice(0,7),tx,payments,transfers,loans);
 assert.equal(balances.find(x=>x.method==="Efectivo").balance,156);
 assert.equal(balances.find(x=>x.method==="Cuenta Banco").balance,55);
 assert.equal([...allocateExpensePayments(payments,tx).values()].reduce((a,b)=>a+b,0),20);
 assert.equal(tx.filter(x=>x.kind==="income" && x.status==="paid").length,4);
 const competing={kind:"expense_payment",date,amount:20,method:"Efectivo",notes:""};
 const competingPlan=success(await preview(competing),"Saldo para abonos concurrentes");
 const competingResults=await Promise.all([execute(crypto.randomUUID(),competing,competingPlan),execute(crypto.randomUUID(),competing,competingPlan)]);
 assert.deepEqual(competingResults.map(x=>x.status).sort(),[200,409]);
 console.log("Dos abonos de $20 compitiendo por $30: solo uno confirmado.");
 console.log("Operaciones confirmadas: caja efectiva $156, banco $55, abonos $20, pendiente $30, duplicados legítimos separados.");
} else if(phase==="disabled") {
 const accounts=JSON.parse(readFileSync(path,"utf8"));
 denied(await rpc("pretty_salon_dot_lookup",accounts.dot.access_token,{p_query:""}),"Permiso salón revocado");
 success(await rpc("reminder_dot_snapshot",accounts.dot.access_token),"Recordatorios aún activo");
 console.log("Revocación de salón independiente confirmada.");
} else if(phase==="recordatorios-disabled") {
 const accounts=JSON.parse(readFileSync(path,"utf8"));
 denied(await rpc("reminder_dot_snapshot",accounts.dot.access_token),"Recordatorios revocado");
 success(await rpc("pretty_salon_dot_lookup",accounts.dot.access_token,{p_query:""}),"Salón aún activo");
 console.log("Revocación de Recordatorios independiente confirmada.");
} else throw new Error("Fase desconocida");
