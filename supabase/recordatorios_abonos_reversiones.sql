begin;

-- Importe nominal individual usando el mismo reparto de centavos que el calendario.
create or replace function public.reminder_obligation_amount(p_owner uuid,p_case uuid,p_purchase uuid,p_person uuid,p_number integer)
returns numeric language plpgsql stable set search_path=pg_catalog as $$
declare v record; v_cents bigint; v_count integer;
begin
  select c.case_type,p.amount,p.installment_count,s.amount share_amount into v
    from public.reminder_shared_cases c join public.reminder_shared_purchases p on p.case_id=c.id and p.owner_id=c.owner_id
    join public.reminder_case_participants u on u.case_id=c.id and u.owner_id=c.owner_id
    join public.reminder_purchase_shares s on s.purchase_id=p.id and s.participant_id=u.id and s.owner_id=c.owner_id
    where c.owner_id=p_owner and c.id=p_case and p.id=p_purchase and u.id=p_person;
  if not found then raise exception 'Obligación inexistente o ajena.' using errcode='42501'; end if;
  v_cents := (v.share_amount*100)::bigint;
  v_count := case when v.case_type='shared' then 1 else v.installment_count end;
  if v.case_type='shared' and v_cents <> (select ceil(v.amount*100/count(*)) from public.reminder_case_participants where owner_id=p_owner and case_id=p_case) then
    raise exception 'Responsabilidad compartida requiere conciliación.' using errcode='23503';
  end if;
  if p_number is null or p_number<1 or p_number>v_count then raise exception 'Cuota inválida.' using errcode='22023'; end if;
  return (v_cents/v_count + case when p_number<=v_cents%v_count then 1 else 0 end)/100.0;
end $$;
revoke all on function public.reminder_obligation_amount(uuid,uuid,uuid,uuid,integer) from public,anon,authenticated;

create or replace function public.reminder_pay_card(
 p_owner_id uuid,p_operation_id uuid,p_case_id uuid,p_purchase_id uuid,p_participant_id uuid,
 p_installment_number integer,p_application_id uuid,p_amount numeric,p_paid_at date,p_notes text
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 v_hash text; v_existing public.reminder_financial_operations%rowtype;
 v_application public.reminder_obligation_applications%rowtype;
 v_card uuid; v_due numeric; v_covered numeric; v_funds numeric; v_paid numeric;
 v_fund uuid; v_card_application uuid; v_result jsonb; v_type text;
begin
 if auth.uid() is null or p_owner_id is distinct from auth.uid() then raise exception 'Sesión ajena.' using errcode='42501'; end if;
 if p_operation_id is null or p_paid_at is null or not isfinite(p_paid_at)
   or p_amount is null or not(p_amount>0 and p_amount<=9999999999.99 and p_amount=trunc(p_amount,2)) then
   raise exception 'Datos o importe inválidos.' using errcode='22023';
 end if;
 v_hash:=encode(sha256(convert_to(jsonb_build_array('pay_card',p_case_id,p_purchase_id,p_participant_id,p_installment_number,p_application_id,
   (p_amount*100)::bigint,p_paid_at,btrim(coalesce(p_notes,'')))::text,'UTF8')),'hex');
 perform public.reminder_lock_owner(p_owner_id);
 select * into v_existing from public.reminder_financial_operations where owner_id=p_owner_id and id=p_operation_id;
 if found then
   if v_existing.request_hash<>v_hash or v_existing.operation_type not in ('advance','card_payment') then raise exception 'Clave de operación en conflicto.' using errcode='22023'; end if;
   return v_existing.result;
 end if;
 perform public.reminder_lock_receipt_targets(p_owner_id,null,jsonb_build_object('targets',jsonb_build_array(jsonb_build_object('case_id',p_case_id,'purchase_id',p_purchase_id))));
 v_due:=public.reminder_obligation_amount(p_owner_id,p_case_id,p_purchase_id,p_participant_id,p_installment_number);
 select card_id into v_card from public.reminder_shared_purchases where owner_id=p_owner_id and id=p_purchase_id and case_id=p_case_id;
 if v_card is null or not exists(select 1 from public.reminder_credit_cards where owner_id=p_owner_id and id=v_card) then raise exception 'Tarjeta inexistente o ajena.' using errcode='42501'; end if;
 -- Una fuente histórica sin atribución íntegra debe conciliarse antes de abonar.
 if exists(select 1 from public.reminder_shared_payments p where p.owner_id=p_owner_id and p.case_id=p_case_id and p.participant_id=p_participant_id and p.operation_id is null
   and p.amount<>(select coalesce(sum(a.amount),0) from public.reminder_obligation_applications a where a.owner_id=p_owner_id and a.payment_id=p.id and a.reversed_at is null))
 or exists(select 1 from public.reminder_fund_allocations f join public.reminder_shared_payments p on p.id=f.payment_id
   where f.owner_id=p_owner_id and p.owner_id=p_owner_id and p.case_id=p_case_id and p.participant_id=p_participant_id and f.source_type='legacy' and f.destination_type='card'
   and f.amount<>(select coalesce(sum(a.amount),0) from public.reminder_card_applications a where a.owner_id=p_owner_id and a.fund_allocation_id=f.id)) then
   raise exception 'Cobertura histórica pendiente de conciliación.' using errcode='23503';
 end if;
 select coalesce(sum(amount),0) into v_covered from public.reminder_card_applications where owner_id=p_owner_id and case_id=p_case_id and purchase_id=p_purchase_id and participant_id=p_participant_id and installment_number=p_installment_number;
 if p_amount>v_due-v_covered then raise exception 'El abono supera el saldo de tarjeta de la obligación.' using errcode='22023'; end if;
 if p_application_id is null then
   v_type:='advance';
   select coalesce(sum(amount),0) into v_paid from public.reminder_obligation_applications where owner_id=p_owner_id and case_id=p_case_id and purchase_id=p_purchase_id and participant_id=p_participant_id and installment_number=p_installment_number and reversed_at is null;
   if p_amount>v_due-v_paid-(select coalesce(sum(a.amount),0) from public.reminder_card_applications a where a.owner_id=p_owner_id and a.case_id=p_case_id and a.purchase_id=p_purchase_id and a.participant_id=p_participant_id and a.installment_number=p_installment_number and a.source_type='owner_advance')+
     (select coalesce(sum(f.amount),0) from public.reminder_fund_allocations f where f.owner_id=p_owner_id and f.case_id=p_case_id and f.purchase_id=p_purchase_id and f.participant_id=p_participant_id and f.installment_number=p_installment_number and f.destination_type='recovery' and f.reversed_at is null)
   then raise exception 'El adelanto supera la deuda del participante pendiente de adelantar.' using errcode='22023'; end if;
 else
   v_type:='card_payment';
   select * into v_application from public.reminder_obligation_applications where owner_id=p_owner_id and id=p_application_id
     and case_id=p_case_id and purchase_id=p_purchase_id and participant_id=p_participant_id and installment_number=p_installment_number and origin='confirmed' and reversed_at is null for update;
   if not found then raise exception 'Asignación inexistente, ajena, histórica o revertida.' using errcode='42501'; end if;
   select v_application.amount-coalesce(sum(amount),0) into v_funds from public.reminder_fund_allocations where owner_id=p_owner_id and obligation_application_id=p_application_id and reversed_at is null;
   if p_amount>v_funds then raise exception 'Importe superior a fondos disponibles de la asignación.' using errcode='22023'; end if;
 end if;
 insert into public.reminder_financial_operations(owner_id,id,operation_type,request_hash) values(p_owner_id,p_operation_id,v_type,v_hash);
 insert into public.reminder_fund_allocations(owner_id,case_id,payment_id,amount,allocated_at,destination_type,card_id,notes,source_type,operation_id,purchase_id,participant_id,installment_number,obligation_application_id)
 values(p_owner_id,p_case_id,v_application.payment_id,p_amount,p_paid_at,'card',v_card,btrim(coalesce(p_notes,'')),case when p_application_id is null then 'owner_advance' else 'payment' end,p_operation_id,p_purchase_id,p_participant_id,p_installment_number,p_application_id)
 returning id into v_fund;
 insert into public.reminder_card_applications(owner_id,case_id,fund_allocation_id,payment_id,purchase_id,participant_id,installment_number,card_id,amount,operation_id,origin,source_type)
 values(p_owner_id,p_case_id,v_fund,v_application.payment_id,p_purchase_id,p_participant_id,p_installment_number,v_card,p_amount,p_operation_id,'confirmed',case when p_application_id is null then 'owner_advance' else 'payment' end)
 returning id into v_card_application;
 v_result:=jsonb_build_object('status','confirmed','allocation_id',v_fund,'card_application_id',v_card_application);
 update public.reminder_financial_operations set result=v_result where owner_id=p_owner_id and id=p_operation_id;
 return v_result;
end $$;

create or replace function public.reminder_reverse_application(p_owner_id uuid,p_operation_id uuid,p_application_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare v_hash text; v_existing public.reminder_financial_operations%rowtype; v_app public.reminder_obligation_applications%rowtype; v_receipt uuid; v_result jsonb;
begin
 if auth.uid() is null or p_owner_id is distinct from auth.uid() then raise exception 'Sesión ajena.' using errcode='42501'; end if;
 if p_operation_id is null or p_application_id is null or btrim(coalesce(p_reason,''))='' then raise exception 'Indicá el motivo de reversión.' using errcode='22023'; end if;
 v_hash:=encode(sha256(convert_to(jsonb_build_array('reverse_application',p_application_id,btrim(p_reason))::text,'UTF8')),'hex');
 perform public.reminder_lock_owner(p_owner_id);
 select * into v_existing from public.reminder_financial_operations where owner_id=p_owner_id and id=p_operation_id;
 if found then
   if v_existing.operation_type<>'reversal' or v_existing.request_hash<>v_hash then raise exception 'Clave de operación en conflicto.' using errcode='22023'; end if;
   return v_existing.result;
 end if;
 select * into v_app from public.reminder_obligation_applications where owner_id=p_owner_id and id=p_application_id and origin='confirmed' and reversed_at is null for update;
 if not found then raise exception 'Asignación inexistente, ajena, histórica o ya revertida.' using errcode='42501'; end if;
 select receipt_id into v_receipt from public.reminder_shared_payments where owner_id=p_owner_id and id=v_app.payment_id;
 if v_receipt is null then raise exception 'La asignación requiere conciliación de su recepción.' using errcode='23503'; end if;
 if exists(select 1 from public.reminder_fund_allocations where owner_id=p_owner_id and obligation_application_id=v_app.id and destination_type='card') then
   raise exception 'La asignación ya financió un abono a tarjeta.' using errcode='23503';
 end if;
 if exists(select 1 from public.reminder_obligation_applications where owner_id=p_owner_id and case_id=v_app.case_id and purchase_id=v_app.purchase_id and participant_id=v_app.participant_id and installment_number>v_app.installment_number and reversed_at is null) then
   raise exception 'Una cuota posterior depende de esta asignación; revertí primero la posterior.' using errcode='23503';
 end if;
 insert into public.reminder_financial_operations(owner_id,id,operation_type,request_hash,notes) values(p_owner_id,p_operation_id,'reversal',v_hash,btrim(p_reason));
 update public.reminder_fund_allocations set reversed_at=now(),reversal_operation_id=p_operation_id
   where owner_id=p_owner_id and obligation_application_id=v_app.id and destination_type='recovery' and reversed_at is null;
 update public.reminder_obligation_applications set reversed_at=now(),reversal_operation_id=p_operation_id where id=v_app.id and owner_id=p_owner_id;
 v_result:=jsonb_build_object('status','confirmed','receipt_id',v_receipt,'application_id',v_app.id,'returned_cents',(v_app.amount*100)::bigint);
 update public.reminder_financial_operations set result=v_result where owner_id=p_owner_id and id=p_operation_id;
 return v_result;
end $$;
revoke all on function public.reminder_pay_card(uuid,uuid,uuid,uuid,uuid,integer,uuid,numeric,date,text) from public,anon,authenticated;
grant execute on function public.reminder_pay_card(uuid,uuid,uuid,uuid,uuid,integer,uuid,numeric,date,text) to authenticated;
revoke all on function public.reminder_reverse_application(uuid,uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.reminder_reverse_application(uuid,uuid,uuid,text) to authenticated;
-- Pago realizado por el responsable directamente al emisor: no se inventa un ingreso
-- bancario. La asignación y el abono real se confirman juntos, sin pasar por un remanente.
create or replace function public.reminder_direct_participant_payment(
 p_owner_id uuid,p_operation_id uuid,p_case_id uuid,p_purchase_id uuid,p_participant_id uuid,
 p_card_id uuid,p_amount numeric,p_paid_at date,p_notes text
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare v_request jsonb; v_plan jsonb; v_hash text; v_existing public.reminder_financial_operations%rowtype;
 v_payment uuid; v_app uuid; v_fund uuid; v_row record; v_card_covered numeric; v_result jsonb;
begin
 if auth.uid() is null or p_owner_id is distinct from auth.uid() then raise exception 'Sesión ajena.' using errcode='42501'; end if;
 if p_operation_id is null or p_card_id is null or p_case_id is null or p_purchase_id is null or p_participant_id is null
 or p_paid_at is null or not isfinite(p_paid_at) or p_amount is null or not(p_amount>0 and p_amount<=9999999999.99 and p_amount=trunc(p_amount,2)) then
   raise exception 'Datos de pago directo inválidos.' using errcode='22023';
 end if;
 v_request:=jsonb_build_object('owner_id',p_owner_id,'account_id',null,'amount_cents',(p_amount*100)::bigint,
   'targets',jsonb_build_array(jsonb_build_object('case_id',p_case_id,'purchase_id',p_purchase_id,'participant_id',p_participant_id,'amount_cents',(p_amount*100)::bigint)));
 v_hash:=encode(sha256(convert_to(jsonb_build_array('direct_participant_payment',v_request,p_card_id,p_paid_at,btrim(coalesce(p_notes,'')))::text,'UTF8')),'hex');
 perform public.reminder_lock_owner(p_owner_id);
 select * into v_existing from public.reminder_financial_operations where owner_id=p_owner_id and id=p_operation_id;
 if found then
   if v_existing.operation_type<>'card_payment' or v_existing.request_hash<>v_hash then raise exception 'Clave de operación en conflicto.' using errcode='22023'; end if;
   return v_existing.result;
 end if;
 perform public.reminder_lock_receipt_targets(p_owner_id,null,v_request);
 v_plan:=public.reminder_receipt_plan(v_request);
 if v_plan->>'status'<>'ready' then raise exception 'La obligación requiere conciliación.' using errcode='23503'; end if;
 if (v_plan->>'remaining_cents')::bigint<>0 or (v_plan->>'recovered_cents')::bigint<>0 then
   raise exception 'El pago directo excede la deuda o requiere recuperar fondos propios en una cuenta.' using errcode='22023';
 end if;
 for v_row in select * from jsonb_to_recordset(v_plan->'applications') t(card_id uuid,installment_number integer,assigned_cents bigint,amount_cents bigint) loop
   select coalesce(sum(amount*100),0) into v_card_covered from public.reminder_card_applications
     where owner_id=p_owner_id and case_id=p_case_id and purchase_id=p_purchase_id and participant_id=p_participant_id and installment_number=v_row.installment_number;
   if v_row.card_id is distinct from p_card_id or v_row.amount_cents>v_row.assigned_cents-v_card_covered then
     raise exception 'La tarjeta o su saldo no coincide con el pago directo.' using errcode='22023';
   end if;
 end loop;
 insert into public.reminder_financial_operations(owner_id,id,operation_type,request_hash) values(p_owner_id,p_operation_id,'card_payment',v_hash);
 insert into public.reminder_shared_payments(owner_id,case_id,participant_id,amount,paid_at,route,card_id,notes,operation_id)
 values(p_owner_id,p_case_id,p_participant_id,p_amount,p_paid_at,'direct_card',p_card_id,btrim(coalesce(p_notes,'')),p_operation_id) returning id into v_payment;
 for v_row in select * from jsonb_to_recordset(v_plan->'applications') t(installment_number integer,amount_cents bigint) loop
   insert into public.reminder_obligation_applications(owner_id,case_id,payment_id,purchase_id,participant_id,installment_number,amount,operation_id,origin)
   values(p_owner_id,p_case_id,v_payment,p_purchase_id,p_participant_id,v_row.installment_number,v_row.amount_cents/100.0,p_operation_id,'confirmed') returning id into v_app;
   insert into public.reminder_fund_allocations(owner_id,case_id,payment_id,amount,allocated_at,destination_type,card_id,notes,source_type,operation_id,purchase_id,participant_id,installment_number,obligation_application_id)
   values(p_owner_id,p_case_id,v_payment,v_row.amount_cents/100.0,p_paid_at,'card',p_card_id,'Pago directo a la tarjeta','payment',p_operation_id,p_purchase_id,p_participant_id,v_row.installment_number,v_app) returning id into v_fund;
   insert into public.reminder_card_applications(owner_id,case_id,fund_allocation_id,payment_id,purchase_id,participant_id,installment_number,card_id,amount,operation_id,origin,source_type)
   values(p_owner_id,p_case_id,v_fund,v_payment,p_purchase_id,p_participant_id,v_row.installment_number,p_card_id,v_row.amount_cents/100.0,p_operation_id,'confirmed','payment');
 end loop;
 v_result:=jsonb_build_object('status','confirmed','payment_id',v_payment,'preview',v_plan);
 update public.reminder_financial_operations set result=v_result where owner_id=p_owner_id and id=p_operation_id;
 return v_result;
end $$;
revoke all on function public.reminder_direct_participant_payment(uuid,uuid,uuid,uuid,uuid,uuid,numeric,date,text) from public,anon,authenticated;
grant execute on function public.reminder_direct_participant_payment(uuid,uuid,uuid,uuid,uuid,uuid,numeric,date,text) to authenticated;
commit;
