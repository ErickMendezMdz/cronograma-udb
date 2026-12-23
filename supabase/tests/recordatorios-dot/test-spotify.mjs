// Prueba aislada: usa las mismas cuentas y servicios del guion Dot existente.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
const [phase, scratch] = process.argv.slice(2);
assert.match(scratch, /^\/tmp\/dot-integration\.[A-Za-z0-9]+$/);
const { restUrl } = JSON.parse(readFileSync(join(scratch,"config.json"),"utf8"));
assert.match(restUrl,/^http:\/\/127\.0\.0\.1:\d+$/);
const accounts=JSON.parse(readFileSync(join(scratch,"sessions.json"),"utf8"));
const ids={a:"00000000-0000-4000-8000-000000000101",b:"00000000-0000-4000-8000-000000000102",c:"00000000-0000-4000-8000-000000000103",other:"00000000-0000-4000-8000-000000000104"};
if(phase==="fixtures"){
 console.log(`insert into public.spotify_family_members(id,owner_id,name,monthly_amount,start_month) values
 ('${ids.a}','${accounts.erick.id}','Spotify A',5,to_char(now() at time zone 'America/El_Salvador','YYYY-MM')),
 ('${ids.b}','${accounts.erick.id}','Spotify B',5,to_char((now() at time zone 'America/El_Salvador')-interval '2 months','YYYY-MM')),
 ('${ids.c}','${accounts.erick.id}','Spotify C',5,to_char((now() at time zone 'America/El_Salvador')-interval '1 month','YYYY-MM')),
 ('${ids.other}','${accounts.other.id}','Spotify ajeno',5,to_char(now() at time zone 'America/El_Salvador','YYYY-MM'));
 insert into public.spotify_family_payments(owner_id,member_id,billing_month,amount,payment_date) values
 ('${accounts.erick.id}','${ids.b}',to_char((now() at time zone 'America/El_Salvador')-interval '2 months','YYYY-MM'),2,'2026-01-01'),
 ('${accounts.erick.id}','${ids.b}',to_char((now() at time zone 'America/El_Salvador')-interval '1 month','YYYY-MM'),5,'2026-01-01');
 create function public.fixture_spotify_fail() returns trigger language plpgsql as $$ begin
 if new.notes like '%fallo-ficticio%' then raise exception 'Fallo ficticio de persistencia Spotify'; end if; return new; end $$;
 create trigger fixture_spotify_fail before insert or update on public.spotify_family_payments for each row execute function public.fixture_spotify_fail();
 revoke all on function public.fixture_spotify_fail() from public,anon,authenticated,reminder_dot;`);
} else if(phase==="exercise"){
 const dot=accounts.dot.access_token, owner=accounts.erick.access_token, other=accounts.other.access_token;
 async function call(path,token,body,method=body===undefined?"GET":"POST"){
  const response=await fetch(restUrl+path,{method,headers:{"Content-Type":"application/json",Authorization:"Bearer "+token},...(body===undefined?{}:{body:JSON.stringify(body)})});
  const raw=await response.text(); let data; try{data=JSON.parse(raw);}catch{data=null;}return {status:response.status,data};
 }
 const rpc=(name,token,body={})=>call("/rpc/"+name,token,body);
 function ok(r,label){assert.ok(r.status>=200&&r.status<300,label+" "+r.status+" "+(r.data?.message??""));return r.data;}
 const snapshot=ok(await rpc("reminder_dot_snapshot",dot),"Obligaciones Rec");
 const monthly=()=>rpc("reminder_dot_spotify_snapshot",dot);
 const initial=ok(await monthly(),"Obligaciones Spotify");
 assert.equal(initial.some(x=>x.member_id===ids.other),false);
 assert.equal(initial.filter(x=>x.member_id===ids.b).length,2); // salta el mes intermedio ya pagado
 const month=id=>initial.find(x=>x.member_id===id).billing_month;
 const target=(id,amount)=>({member_id:id,billing_month:month(id),amount});
 const rec={case_id:snapshot.cases[0].id,purchase_id:snapshot.purchases[0].id,participant_id:snapshot.participants[0].id,amount:20};
 const request=(reference,amount,spotify=[],targets=[])=>({p_reference:reference,p_email_message_id:reference,p_account_id:snapshot.accounts[0].id,p_payer_name:"Persona ficticia",p_amount:amount,p_received_at:"2026-12-23",p_notes:"",p_targets:targets,p_spotify_targets:spotify});
 const submit=async input=>ok(await rpc("reminder_dot_submit_mixed",dot,input),"Borrador");
 const review=async(draft,input)=>ok(await rpc("reminder_dot_review_mixed",owner,{p_proposal_id:draft.proposal_id,p_revision:1,p_payer_name:input.p_payer_name,p_amount:input.p_amount,p_received_at:input.p_received_at,p_notes:input.p_notes,p_targets:input.p_targets,p_spotify_targets:input.p_spotify_targets}),"Revisar");
 const approval=review=>({p_proposal_id:review.proposal.id,p_revision:review.proposal.revision,p_expected_preview:review.preview,p_reviewed_duplicates:review.duplicates,p_distinct_deposit:false});
 const approve=async review=>ok(await rpc("reminder_dot_approve_mixed",owner,approval(review)),"Aprobar");
 const receipts=async()=>ok(await call("/reminder_payment_receipts?select=id,amount",owner),"Recepciones");
 const payments=async()=>ok(await call("/spotify_family_payments?select=id,member_id,billing_month,amount",owner),"Pagos");
 assert.equal((await call("/spotify_family_payments?select=id",dot)).status,403);
 assert.equal((await call("/spotify_family_payments",dot,{owner_id:accounts.erick.id})).status,403);
 assert.equal((await rpc("reminder_dot_spotify_review_snapshot",dot)).status,403);
 assert.equal((await rpc("reminder_dot_submit_mixed",dot,request("ajeno",5,[target(ids.a,5)].map(x=>({...x,member_id:ids.other}))))).status,403);
 // Spotify exclusivo: conserva únicamente el depósito aprobado y su aplicación.
 const pureInput=request("Spotify-exclusivo",5,[target(ids.a,5)]);
 const pure=await submit(pureInput);
 assert.equal((await payments()).filter(x=>x.member_id===ids.a).length,0);
 const pureReview=await review(pure,pureInput);
 assert.equal((await rpc("reminder_dot_approve_mixed",dot,approval(pureReview))).status,403);
 assert.equal((await rpc("reminder_dot_approve_mixed",other,approval(pureReview))).status,403);
 assert.equal((await rpc("reminder_dot_approve",owner,approval(pureReview))).status,409);
 const pureResult=await approve(pureReview);
 assert.equal(pureResult.receipt_id,null); assert.equal(pureResult.spotify_result.length,1);
 assert.deepEqual(await approve(pureReview),pureResult);
 assert.equal((await submit(pureInput)).proposal_id,pure.proposal_id);
 assert.equal((await receipts()).length,0);
 const legacyInput={...pureInput};delete legacyInput.p_spotify_targets;
 assert.equal((await rpc("reminder_dot_submit",dot,legacyInput)).status,409);
 const already=await submit(request("ya-pagada",5,[target(ids.a,5)]));
 const alreadyReview=await review(already,request("ya-pagada",5,[target(ids.a,5)]));
 assert.equal(alreadyReview.preview.status,"reconciliation_required");
 assert.ok(["duplicate_review_required","reconciliation_required"].includes((await approve(alreadyReview)).status));
 // Fallo de escritura Spotify después de insertar Rec: revierte todo.
 const faultInput=request("fallo-ficticio",25,[target(ids.b,5)],[rec]);
 const fault=await submit(faultInput);const faultReview=await review(fault,faultInput);
 const faultResult=await rpc("reminder_dot_approve_mixed",owner,approval(faultReview));
 assert.ok(faultResult.status>=400);assert.equal((await receipts()).length,0);
 assert.equal((await payments()).filter(x=>x.member_id===ids.b).length,2);
 assert.equal(ok(await call("/reminder_obligation_applications?select=id",owner),"Aplicaciones tras fallo").length,0);
 assert.equal(ok(await rpc("reminder_dot_list",owner,{p_offset:0}),"Borradores tras fallo").find(x=>x.id===fault.proposal_id).status,"pending");
 // Depósito mixto: $3 completa primera cuota, salta la ya pagada, $2 queda parcial, $20 a Rec.
 const mixedInput=request("mixto",25,[target(ids.b,5)],[rec]);
 const originalMixed={...mixedInput,p_targets:[{...rec,amount:19}]};
 const mixed=await submit(originalMixed);
 assert.deepEqual(await submit(originalMixed),mixed);
 const mixedReview=await review(mixed,mixedInput);
 assert.equal(mixedReview.proposal.revision,2);
 assert.equal((await rpc("reminder_dot_approve_mixed",owner,{...approval(mixedReview),p_revision:1})).status,409);
 assert.equal(mixedReview.preview.spotify_cents,500);assert.equal(mixedReview.preview.applied_cents,2000);
 assert.deepEqual(mixedReview.preview.spotify_applications.map(x=>x.amount_cents),[300,200]);
 const results=await Promise.all([approve(mixedReview),approve(mixedReview)]);
 assert.equal(results[0].receipt_id,results[1].receipt_id);
 assert.equal(results[0].spotify_result.length,2);
 assert.deepEqual((await receipts()).map(x=>x.amount),[20]);
 const bPayments=(await payments()).filter(x=>x.member_id===ids.b).sort((a,b)=>a.billing_month.localeCompare(b.billing_month));
 assert.deepEqual(bPayments.map(x=>x.amount),[5,5,2]);
 // Rechazo sin modificar pagos.
 const rejectedInput=request("rechazado",5,[target(ids.c,5)]);const rejected=await submit(rejectedInput);
 const before=await payments();
 assert.equal(ok(await rpc("reminder_dot_reject",owner,{p_proposal_id:rejected.proposal_id,p_revision:1,p_reason:"Ficticio"}),"Rechazo").status,"rejected");
 assert.deepEqual(await payments(),before);
 // Cambio manual entre revisión y confirmación: debe redistribuir el importe y pedir nueva revisión.
 const changingInput=request("saldo-cambio",5,[target(ids.c,5)]);const changing=await submit(changingInput);const beforeReview=await review(changing,changingInput);
 ok(await call("/spotify_family_payments",owner,{owner_id:accounts.erick.id,member_id:ids.c,billing_month:month(ids.c),amount:1,payment_date:"2026-01-01"}),"Pago manual previo");
 const changed=await approve(beforeReview);assert.equal(changed.status,"review_required");
 assert.deepEqual(changed.preview.spotify_applications.map(x=>x.amount_cents),[400,100]);
 const confirmed=await approve({...beforeReview,preview:changed.preview});assert.equal(confirmed.status,"confirmed");
 assert.equal((await receipts()).length,1);
 const cPayments=(await payments()).filter(x=>x.member_id===ids.c).sort((a,b)=>a.billing_month.localeCompare(b.billing_month));
 assert.deepEqual(cPayments.map(x=>x.amount),[5,1]);
 const oldPlainInput=request("legado-simple",1,[],[{...rec,amount:1}]);delete oldPlainInput.p_spotify_targets;
 const oldPlain=ok(await rpc("reminder_dot_submit",dot,oldPlainInput),"Propuesta antigua");
 const oldReview=ok(await rpc("reminder_dot_review",owner,{p_proposal_id:oldPlain.proposal_id,p_revision:1,p_payer_name:oldPlainInput.p_payer_name,p_amount:1,p_received_at:oldPlainInput.p_received_at,p_notes:"",p_targets:oldPlainInput.p_targets}),"Revisión antigua");
 assert.equal(Object.hasOwn(oldReview.proposal.request,"p_spotify_targets"),false);
 assert.equal(oldReview.preview.status,"ready");
 console.log("Spotify exclusivo, mixto $20+$5, mensualidad pagada, rollback, rechazo, reintento y saldo cambiado verificados.");
} else throw new Error("Fase desconocida");
