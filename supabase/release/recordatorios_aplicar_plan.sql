\set ON_ERROR_STOP on
-- Solo para una ventana autorizada, con el plan revisado y todas las escrituras pausadas.
-- Invocar con -v plan_file=/ruta/privada/plan.sql. El archivo se genera offline.
begin;
set local lock_timeout = '10s';
set local standard_conforming_strings = on;
lock table public.reminder_credit_cards,public.reminder_savings_accounts,public.reminder_shared_cases,
 public.reminder_case_participants,public.reminder_shared_purchases,public.reminder_purchase_shares,
 public.reminder_shared_payments,public.reminder_fund_allocations,public.reminder_financial_operations,
 public.reminder_payment_receipts,public.reminder_obligation_applications,public.reminder_card_applications in access exclusive mode;
\ir recordatorios_verificar_pausa.sql
\ir recordatorios_snapshot_source.sql
create temp table reconstruction_plan(data jsonb not null) on commit drop;
\i :plan_file
create temp table current_reconstruction_snapshot(data jsonb not null) on commit drop;
insert into current_reconstruction_snapshot values (:'snapshot'::jsonb);
do $$
declare plan jsonb; current_snapshot jsonb; operation jsonb; owner uuid; op_id uuid;
begin
 select data into strict plan from reconstruction_plan;
 select data into strict current_snapshot from current_reconstruction_snapshot;
 if plan->>'ready' is distinct from 'true' or plan->>'sourceHash' is distinct from current_snapshot->>'sourceHash' then
  raise exception 'Plan no aprobado o fotografía modificada. Repetir conciliación.';
 end if;
 if exists (select 1 from jsonb_each_text(current_snapshot->'data'->'newFinancialCounts') where key<>'legacyOperations' and value::bigint<>0) then
  raise exception 'Reconstrucción inicial incompatible con movimientos financieros existentes.';
 end if;
 for operation in select jsonb_array_elements(plan->'operations') loop
  owner := (operation->>'ownerId')::uuid;
  op_id := (operation->>'operationId')::uuid;
  insert into public.reminder_financial_operations(owner_id,id,operation_type,request_hash,result,notes)
   values(owner,op_id,'historical_reconstruction',operation->>'hash',operation->'audit','Reconstrucción histórica revisada');
  insert into public.reminder_obligation_applications(owner_id,case_id,payment_id,purchase_id,participant_id,installment_number,amount,operation_id,origin)
   select owner,"caseId","paymentId","purchaseId","participantId","installmentNumber","amountCents"/100.0,op_id,'historical_reconstructed'
   from jsonb_to_recordset(operation->'applications') r("caseId" uuid,"paymentId" uuid,"purchaseId" uuid,"participantId" uuid,"installmentNumber" integer,"amountCents" bigint);
  insert into public.reminder_card_applications(owner_id,case_id,fund_allocation_id,payment_id,purchase_id,participant_id,installment_number,card_id,amount,operation_id,origin,source_type)
   select owner,"caseId","fundAllocationId","paymentId","purchaseId","participantId","installmentNumber","cardId","amountCents"/100.0,op_id,'historical_reconstructed','legacy'
   from jsonb_to_recordset(operation->'cardApplications') r("caseId" uuid,"fundAllocationId" uuid,"paymentId" uuid,"purchaseId" uuid,"participantId" uuid,"installmentNumber" integer,"cardId" uuid,"amountCents" bigint);
 end loop;
 -- En esta versión, todo crédito histórico o cobertura TC excedente está pendiente de conciliación.
 -- Por ello, ninguna fuente monetaria relevante puede quedar parcialmente atribuida.
 if exists(select 1 from public.reminder_shared_payments p where p.operation_id is null
   and p.amount<>(select coalesce(sum(a.amount),0) from public.reminder_obligation_applications a where a.payment_id=p.id and a.owner_id=p.owner_id))
  or exists(select 1 from public.reminder_fund_allocations f where f.source_type='legacy' and f.destination_type='card'
   and f.amount<>(select coalesce(sum(a.amount),0) from public.reminder_card_applications a where a.fund_allocation_id=f.id and a.owner_id=f.owner_id)) then
   raise exception 'Atribución monetaria incompleta o excedente; se revierte el plan.';
 end if;
end $$;
commit;
