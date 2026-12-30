-- Incremental sobre recordatorios_dot_directos.sql. Las propuestas anteriores
-- conservan sus identificadores, revisiones y resultados.
begin;
alter table reminder_dot_private.direct_proposals
  add column if not exists targets jsonb,
  alter column case_id drop not null,
  alter column purchase_id drop not null,
  alter column participant_id drop not null,
  drop constraint if exists direct_proposal_targets_check,
  add constraint direct_proposal_targets_check check (
    (targets is null and case_id is not null and purchase_id is not null and participant_id is not null)
    or (targets is not null and jsonb_typeof(targets)='array' and jsonb_array_length(targets)>1
      and case_id is null and purchase_id is null and participant_id is null)
  );

-- Misma representación en centavos que el plan financiero, también para filas antiguas.
create or replace function reminder_dot_private.direct_targets(p reminder_dot_private.direct_proposals)
returns jsonb language sql stable set search_path=pg_catalog as $$
  select coalesce(p.targets,jsonb_build_array(jsonb_build_object(
    'case_id',p.case_id,'purchase_id',p.purchase_id,'participant_id',p.participant_id,
    'amount_cents',(p.amount*100)::bigint)))
$$;

-- El cálculo es común al pago manual y a la propuesta. Nunca se crea una recepción.
create or replace function reminder_dot_private.direct_financial_plan(p_request jsonb,p_card_id uuid)
returns jsonb language plpgsql stable set search_path=pg_catalog as $$
declare
  v_plan jsonb:=public.reminder_receipt_plan(p_request);
  v_issue text;
begin
  if v_plan->>'status'<>'ready' then
    v_issue:='La obligación requiere conciliación.';
  elsif (v_plan->>'remaining_cents')::bigint<>0 then
    v_issue:='El monto supera el saldo pendiente de una compra.';
  elsif (v_plan->>'recovered_cents')::bigint<>0 then
    v_issue:='Hay adelantos propios pendientes de recuperar.';
  elsif exists (
    select 1 from jsonb_to_recordset(v_plan->'applications') a(case_id uuid,purchase_id uuid,participant_id uuid,
      card_id uuid,installment_number integer,assigned_cents bigint,amount_cents bigint)
    where a.card_id is distinct from p_card_id or a.amount_cents+(
      select coalesce(sum(x.amount*100),0) from public.reminder_card_applications x
      where x.owner_id=(p_request->>'owner_id')::uuid and x.case_id=a.case_id and x.purchase_id=a.purchase_id
        and x.participant_id=a.participant_id and x.installment_number=a.installment_number)>a.assigned_cents
  ) then
    v_issue:='La tarjeta o su saldo no coincide con el pago directo.';
  end if;
  return v_plan||jsonb_build_object('issue',v_issue);
end $$;

-- Una operación financiera por referencia. Como en los repartos de recepciones,
-- cada caso/responsable recibe un aporte por la suma de sus compras.
create or replace function reminder_dot_private.apply_direct(
  p_owner_id uuid,p_operation_id uuid,p_card_id uuid,p_paid_at date,p_notes text,p_request jsonb
) returns jsonb language plpgsql set search_path=pg_catalog as $$
declare
  v_hash text:=encode(sha256(convert_to(jsonb_build_array('direct_participant_payment',p_request,
    p_card_id,p_paid_at,btrim(coalesce(p_notes,'')))::text,'UTF8')),'hex');
  v_existing public.reminder_financial_operations%rowtype;
  v_plan jsonb;
  v_group record;
  v_row record;
  v_payment uuid;
  v_payments jsonb:='[]';
  v_app uuid;
  v_fund uuid;
  v_result jsonb;
begin
  perform public.reminder_lock_owner(p_owner_id);
  select * into v_existing from public.reminder_financial_operations where owner_id=p_owner_id and id=p_operation_id;
  if found then
    if v_existing.operation_type<>'card_payment' or v_existing.request_hash<>v_hash then
      raise exception 'Clave de operación en conflicto.' using errcode='22023';
    end if;
    return v_existing.result;
  end if;
  perform public.reminder_lock_receipt_targets(p_owner_id,null,p_request);
  v_plan:=reminder_dot_private.direct_financial_plan(p_request,p_card_id);
  if v_plan->>'status'<>'ready' then raise exception 'La obligación requiere conciliación.' using errcode='23503'; end if;
  if v_plan->>'issue' is not null then raise exception '%',v_plan->>'issue' using errcode='22023'; end if;
  v_plan:=v_plan-'issue';
  insert into public.reminder_financial_operations(owner_id,id,operation_type,request_hash)
    values(p_owner_id,p_operation_id,'card_payment',v_hash);
  for v_group in select case_id,participant_id,sum(amount_cents) cents
    from jsonb_to_recordset(v_plan->'applications') a(case_id uuid,participant_id uuid,amount_cents bigint)
    group by case_id,participant_id order by case_id,participant_id
  loop
    insert into public.reminder_shared_payments(owner_id,case_id,participant_id,amount,paid_at,route,card_id,notes,operation_id)
      values(p_owner_id,v_group.case_id,v_group.participant_id,v_group.cents/100.0,p_paid_at,
        'direct_card',p_card_id,btrim(coalesce(p_notes,'')),p_operation_id) returning id into v_payment;
    v_payments:=v_payments||jsonb_build_array(v_payment);
    for v_row in select * from jsonb_to_recordset(v_plan->'applications')
      a(case_id uuid,participant_id uuid,purchase_id uuid,installment_number integer,amount_cents bigint)
      where case_id=v_group.case_id and participant_id=v_group.participant_id
    loop
      insert into public.reminder_obligation_applications(owner_id,case_id,payment_id,purchase_id,participant_id,
        installment_number,amount,operation_id,origin)
        values(p_owner_id,v_group.case_id,v_payment,v_row.purchase_id,v_group.participant_id,
          v_row.installment_number,v_row.amount_cents/100.0,p_operation_id,'confirmed') returning id into v_app;
      insert into public.reminder_fund_allocations(owner_id,case_id,payment_id,amount,allocated_at,destination_type,
        card_id,notes,source_type,operation_id,purchase_id,participant_id,installment_number,obligation_application_id)
        values(p_owner_id,v_group.case_id,v_payment,v_row.amount_cents/100.0,p_paid_at,'card',p_card_id,
          'Pago directo a la tarjeta','payment',p_operation_id,v_row.purchase_id,v_group.participant_id,
          v_row.installment_number,v_app) returning id into v_fund;
      insert into public.reminder_card_applications(owner_id,case_id,fund_allocation_id,payment_id,purchase_id,
        participant_id,installment_number,card_id,amount,operation_id,origin,source_type)
        values(p_owner_id,v_group.case_id,v_fund,v_payment,v_row.purchase_id,v_group.participant_id,
          v_row.installment_number,p_card_id,v_row.amount_cents/100.0,p_operation_id,'confirmed','payment');
    end loop;
  end loop;
  v_result:=jsonb_build_object('status','confirmed','payment_id',v_payments->0,'preview',v_plan);
  if jsonb_array_length(v_payments)>1 then v_result:=v_result||jsonb_build_object('payment_ids',v_payments); end if;
  update public.reminder_financial_operations set result=v_result where owner_id=p_owner_id and id=p_operation_id;
  return v_result;
end $$;

-- Se mantiene la firma y la huella de las operaciones manuales ya confirmadas.
create or replace function public.reminder_direct_participant_payment(
 p_owner_id uuid,p_operation_id uuid,p_case_id uuid,p_purchase_id uuid,p_participant_id uuid,
 p_card_id uuid,p_amount numeric,p_paid_at date,p_notes text
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
begin
  if auth.uid() is null or p_owner_id is distinct from auth.uid() then raise exception 'Sesión ajena.' using errcode='42501'; end if;
  if p_operation_id is null or p_card_id is null or p_case_id is null or p_purchase_id is null or p_participant_id is null
    or p_paid_at is null or not isfinite(p_paid_at) or p_amount is null or not(p_amount>0 and p_amount<=9999999999.99 and p_amount=trunc(p_amount,2)) then
    raise exception 'Datos de pago directo inválidos.' using errcode='22023';
  end if;
  return reminder_dot_private.apply_direct(p_owner_id,p_operation_id,p_card_id,p_paid_at,p_notes,
    jsonb_build_object('owner_id',p_owner_id,'account_id',null,'amount_cents',(p_amount*100)::bigint,
      'targets',jsonb_build_array(jsonb_build_object('case_id',p_case_id,'purchase_id',p_purchase_id,
        'participant_id',p_participant_id,'amount_cents',(p_amount*100)::bigint))));
end $$;

create or replace function reminder_dot_private.direct_plan(p reminder_dot_private.direct_proposals)
returns jsonb language plpgsql stable set search_path=pg_catalog as $$
declare
  v_targets jsonb:=reminder_dot_private.direct_targets(p);
  v_labels jsonb;
  v_plan jsonb;
  v_duplicates jsonb;
begin
  select jsonb_agg(jsonb_build_object('title',c.title,'description',b.description,'participant',u.name,
    'card',t.name,'purchase_id',b.id,'amount_cents',a.amount_cents) order by b.id)
    into v_labels
    from jsonb_to_recordset(v_targets) a(case_id uuid,purchase_id uuid,participant_id uuid,amount_cents bigint)
    join public.reminder_shared_cases c on c.owner_id=p.owner_id and c.id=a.case_id and c.status='active'
    join public.reminder_shared_purchases b on b.owner_id=c.owner_id and b.case_id=c.id and b.id=a.purchase_id
    join public.reminder_case_participants u on u.owner_id=c.owner_id and u.case_id=c.id and u.id=a.participant_id
    join public.reminder_purchase_shares s on s.owner_id=c.owner_id and s.purchase_id=b.id and s.participant_id=u.id
    join public.reminder_credit_cards t on t.owner_id=c.owner_id and t.id=b.card_id and t.id=p.card_id;
  if coalesce(jsonb_array_length(v_labels),0)<>jsonb_array_length(v_targets) then
    return jsonb_build_object('issue','Una compra, tarjeta o responsable no está disponible.',
      'applications','[]'::jsonb,'duplicates','[]'::jsonb);
  end if;
  v_plan:=reminder_dot_private.direct_financial_plan(jsonb_build_object(
    'owner_id',p.owner_id,'account_id',null,'amount_cents',(p.amount*100)::bigint,'targets',v_targets),p.card_id);
  select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'date',m.paid_at,'amount',m.amount,
    'route',m.route,'same_reference',lower(btrim(m.notes))=p.reference) order by m.id),'[]'::jsonb)
    into v_duplicates
    from public.reminder_shared_payments m
    where m.owner_id=p.owner_id and (m.route='direct_card' and m.card_id=p.card_id or exists (
      select 1 from public.reminder_fund_allocations f where f.owner_id=m.owner_id
        and f.payment_id=m.id and f.destination_type='card' and f.card_id=p.card_id))
      and (lower(btrim(m.notes))=p.reference or (m.paid_at=p.paid_at and exists (
        select 1 from jsonb_to_recordset(v_targets) a(case_id uuid,participant_id uuid,amount_cents bigint)
        where a.case_id=m.case_id and a.participant_id=m.participant_id
        group by a.case_id,a.participant_id
        having m.amount*100=sum(a.amount_cents) or bool_or(m.amount*100=a.amount_cents))));
  -- Las propuestas de una compra conservan el formato anterior, incluidas las pendientes.
  if p.targets is null then
    v_labels:=(v_labels->0)-array['purchase_id','amount_cents'];
  else
    v_labels:=jsonb_build_object('purchases',v_labels,'card',v_labels->0->'card');
  end if;
  return v_labels||jsonb_build_object('applications',v_plan->'applications','issue',v_plan->'issue','duplicates',v_duplicates);
end $$;

create or replace function public.reminder_dot_submit_direct_multi(
  p_reference text,p_card_id uuid,p_amount numeric,p_paid_at date,p_targets jsonb
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
  v_owner uuid:=reminder_dot_private.dot_owner();
  v_ref text:=lower(btrim(p_reference));
  v_row reminder_dot_private.direct_proposals%rowtype;
  v_targets jsonb;
  v_total numeric;
begin
  if v_ref is null or length(v_ref) not between 1 and 160 or p_paid_at is null or not isfinite(p_paid_at)
    or p_amount is null or not (p_amount>0 and p_amount<=9999999999.99 and p_amount=trunc(p_amount,2))
    or p_card_id is null or jsonb_typeof(p_targets) is distinct from 'array' then
    raise exception 'Datos de pago directo inválidos.' using errcode='22023';
  end if;
  if jsonb_array_length(p_targets) not between 1 and 50 or exists (
    select 1 from jsonb_array_elements(p_targets) a
    where jsonb_typeof(a)<>'object' or jsonb_typeof(a->'amount') is distinct from 'number'
  ) then raise exception 'Indicá entre 1 y 50 compras con sus importes.' using errcode='22023'; end if;
  if exists(select 1 from jsonb_array_elements(p_targets) a
    where a-array['case_id','purchase_id','participant_id','amount']<>'{}'::jsonb)
    or exists(select 1 from jsonb_to_recordset(p_targets) a(case_id uuid,purchase_id uuid,participant_id uuid,amount numeric)
      where case_id is null or purchase_id is null or participant_id is null
        or not (amount>0 and amount<=9999999999.99 and amount=trunc(amount,2)))
    or exists(select 1 from jsonb_to_recordset(p_targets) a(purchase_id uuid) group by purchase_id having count(*)>1) then
    raise exception 'Cada compra debe aparecer una sola vez con caso, responsable e importe válido.' using errcode='22023';
  end if;
  select sum(amount),jsonb_agg(jsonb_build_object('case_id',case_id,'purchase_id',purchase_id,
    'participant_id',participant_id,'amount_cents',(amount*100)::bigint) order by purchase_id)
    into v_total,v_targets
    from jsonb_to_recordset(p_targets) a(case_id uuid,purchase_id uuid,participant_id uuid,amount numeric);
  if v_total<>p_amount then raise exception 'El reparto debe sumar el total transferido.' using errcode='22023'; end if;

  perform public.reminder_lock_owner(v_owner);
  perform 1 from reminder_dot_private.identities where dot_id=auth.uid() and owner_id=v_owner and active for share;
  if not found then raise exception 'Acceso de Dot deshabilitado.' using errcode='42501'; end if;
  select * into v_row from reminder_dot_private.direct_proposals
    where owner_id=v_owner and card_id=p_card_id and reference=v_ref;
  if found then
    if v_row.dot_id<>auth.uid() or v_row.amount<>p_amount or v_row.paid_at<>p_paid_at
      or reminder_dot_private.direct_targets(v_row)<>v_targets then
      raise exception 'La referencia ya corresponde a otra propuesta.' using errcode='PT409';
    end if;
  else
    v_row.owner_id:=v_owner;
    v_row.card_id:=p_card_id;
    v_row.amount:=p_amount;
    v_row.paid_at:=p_paid_at;
    v_row.reference:=v_ref;
    if jsonb_array_length(v_targets)=1 then
      v_row.case_id:=(v_targets->0->>'case_id')::uuid;
      v_row.purchase_id:=(v_targets->0->>'purchase_id')::uuid;
      v_row.participant_id:=(v_targets->0->>'participant_id')::uuid;
    else
      v_row.targets:=v_targets;
    end if;
    v_row.preview:=reminder_dot_private.direct_plan(v_row);
    if v_row.preview->>'issue' is not null then raise exception '%',v_row.preview->>'issue' using errcode='22023'; end if;
    insert into reminder_dot_private.direct_proposals
      (owner_id,dot_id,card_id,reference,case_id,purchase_id,participant_id,amount,paid_at,preview,targets)
    values (v_owner,auth.uid(),p_card_id,v_ref,v_row.case_id,v_row.purchase_id,v_row.participant_id,
      p_amount,p_paid_at,v_row.preview,v_row.targets)
    returning * into v_row;
  end if;
  return jsonb_build_object('proposal_id',v_row.id,'status',v_row.status,'reference',v_row.reference,
    'applications',v_row.preview->'applications');
end $$;

create or replace function public.reminder_dot_submit_direct(
  p_reference text,p_case_id uuid,p_purchase_id uuid,p_participant_id uuid,p_card_id uuid,
  p_amount numeric,p_paid_at date
) returns jsonb language sql security definer set search_path=pg_catalog as $$
  select public.reminder_dot_submit_direct_multi(p_reference,p_card_id,p_amount,p_paid_at,
    jsonb_build_array(jsonb_build_object('case_id',p_case_id,'purchase_id',p_purchase_id,
      'participant_id',p_participant_id,'amount',p_amount)))
$$;

create or replace function public.reminder_dot_direct_decide(
  p_proposal_id uuid,p_revision integer,p_expected_preview jsonb,p_decision text,p_distinct boolean default false
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
  v_owner uuid:=reminder_dot_private.reviewer();
  v_row reminder_dot_private.direct_proposals%rowtype;
  v_plan jsonb;
  v_result jsonb;
begin
  if p_decision is null or p_decision not in ('approved','rejected') then
    raise exception 'Decisión inválida.' using errcode='22023';
  end if;
  perform public.reminder_lock_owner(v_owner);
  select * into v_row from reminder_dot_private.direct_proposals
    where owner_id=v_owner and id=p_proposal_id for update;
  if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
  if v_row.revision is distinct from p_revision or v_row.preview is distinct from p_expected_preview then
    raise exception 'La revisión cambió. Volvé a consultar la propuesta.' using errcode='PT409';
  end if;
  if v_row.status=p_decision then return reminder_dot_private.direct_view(v_row); end if;
  if v_row.status<>'pending' then raise exception 'La propuesta ya fue resuelta.' using errcode='PT409'; end if;

  if p_decision='approved' then
    perform 1 from reminder_dot_private.identities where owner_id=v_owner and dot_id=v_row.dot_id and active for share;
    if not found then raise exception 'Acceso de Dot revocado.' using errcode='42501'; end if;
    v_plan:=reminder_dot_private.direct_plan(v_row);
    if v_plan is distinct from v_row.preview then
      update reminder_dot_private.direct_proposals set revision=revision+1,preview=v_plan
        where id=v_row.id returning * into v_row;
      return reminder_dot_private.direct_view(v_row)||'{"status":"review_required"}'::jsonb;
    end if;
    if v_plan->>'issue' is not null then raise exception '%' ,v_plan->>'issue' using errcode='PT409'; end if;
    if exists(select 1 from jsonb_array_elements(v_plan->'duplicates') d where (d->>'same_reference')::boolean) then
      raise exception 'Ya existe un pago con esa referencia.' using errcode='PT409';
    end if;
    if jsonb_array_length(v_plan->'duplicates')>0 and p_distinct is not true then
      raise exception 'Revisá las coincidencias antes de confirmar un pago distinto.' using errcode='PT409';
    end if;
    v_result:=reminder_dot_private.apply_direct(v_owner,v_row.id,v_row.card_id,v_row.paid_at,v_row.reference,
      jsonb_build_object('owner_id',v_owner,'account_id',null,'amount_cents',(v_row.amount*100)::bigint,
        'targets',reminder_dot_private.direct_targets(v_row)));
    if v_result->>'status' is distinct from 'confirmed'
      or v_result->'preview'->'applications' is distinct from v_plan->'applications' then
      raise exception 'El reparto cambió durante la confirmación.' using errcode='PT409';
    end if;
  end if;
  update reminder_dot_private.direct_proposals set status=p_decision,decided_by=v_owner,decided_at=now(),
    payment_id=(v_result->>'payment_id')::uuid where id=v_row.id returning * into v_row;
  return reminder_dot_private.direct_view(v_row);
end $$;

revoke all on function reminder_dot_private.direct_targets(reminder_dot_private.direct_proposals),
  reminder_dot_private.direct_financial_plan(jsonb,uuid),
  reminder_dot_private.apply_direct(uuid,uuid,uuid,date,text,jsonb),
  public.reminder_dot_submit_direct_multi(text,uuid,numeric,date,jsonb)
  from public,anon,authenticated,reminder_dot;
grant execute on function public.reminder_dot_submit_direct_multi(text,uuid,numeric,date,jsonb) to reminder_dot;
commit;
