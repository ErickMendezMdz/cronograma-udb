-- Incremental sobre recordatorios_abonos_reversiones.sql y recordatorios_dot.sql.
-- Una propuesta directa tiene tarjeta y compra propias, sin cuenta ni recepción.
begin;

create table if not exists reminder_dot_private.direct_proposals (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id),
  dot_id uuid not null references reminder_dot_private.identities(dot_id),
  card_id uuid not null,
  reference text not null check (length(reference) between 1 and 160),
  case_id uuid not null,
  purchase_id uuid not null,
  participant_id uuid not null,
  amount numeric(12,2) not null check (amount > 0),
  paid_at date not null,
  preview jsonb not null,
  revision integer not null default 1,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid,
  payment_id uuid unique references public.reminder_shared_payments(id),
  unique (owner_id,card_id,reference),
  check ((status='approved')=(payment_id is not null)),
  check ((status='pending')=(decided_at is null)),
  check (decided_by is not distinct from case when status='pending' then null else owner_id end)
);
create index if not exists direct_proposals_owner_idx
  on reminder_dot_private.direct_proposals(owner_id,created_at desc,id);
alter table reminder_dot_private.direct_proposals enable row level security;
revoke all on reminder_dot_private.direct_proposals from public,anon,authenticated,reminder_dot;

-- Complemento de reminder_dot_snapshot. Solo tarjetas vinculadas a compras abiertas.
create or replace function public.reminder_dot_direct_cards() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.dot_owner();
begin
  return (select coalesce(jsonb_agg(jsonb_build_object('purchase_id',p.id,'card_id',t.id,'name',t.name)
    order by p.id),'[]'::jsonb)
    from public.reminder_shared_purchases p
    join public.reminder_shared_cases c on c.id=p.case_id and c.owner_id=p.owner_id
    join public.reminder_credit_cards t on t.id=p.card_id and t.owner_id=p.owner_id
    where p.owner_id=v_owner and c.status='active');
end $$;

-- El mismo plan por obligación que utiliza reminder_direct_participant_payment.
-- Solo se conservan las cuotas y los datos necesarios para revisar el pago.
create or replace function reminder_dot_private.direct_plan(p reminder_dot_private.direct_proposals)
returns jsonb language plpgsql stable set search_path=pg_catalog as $$
declare
  v_plan jsonb;
  v_labels jsonb;
  v_duplicates jsonb;
  v_issue text;
begin
  select jsonb_build_object('title',c.title,'description',b.description,'participant',u.name,'card',t.name)
    into v_labels
    from public.reminder_shared_cases c
    join public.reminder_shared_purchases b on b.owner_id=c.owner_id and b.case_id=c.id
    join public.reminder_case_participants u on u.owner_id=c.owner_id and u.case_id=c.id
    join public.reminder_purchase_shares s on s.owner_id=c.owner_id and s.purchase_id=b.id and s.participant_id=u.id
    join public.reminder_credit_cards t on t.owner_id=c.owner_id and t.id=b.card_id
    where c.owner_id=p.owner_id and c.id=p.case_id and c.status='active'
      and b.id=p.purchase_id and u.id=p.participant_id and t.id=p.card_id;
  if not found then
    return jsonb_build_object('issue','La compra, la tarjeta o el responsable ya no están disponibles.',
      'applications','[]'::jsonb,'duplicates','[]'::jsonb);
  end if;

  v_plan:=public.reminder_receipt_plan(jsonb_build_object(
    'owner_id',p.owner_id,'account_id',null,'amount_cents',(p.amount*100)::bigint,
    'targets',jsonb_build_array(jsonb_build_object('case_id',p.case_id,'purchase_id',p.purchase_id,
      'participant_id',p.participant_id,'amount_cents',(p.amount*100)::bigint))));
  if v_plan->>'status'<>'ready' then
    v_issue:='La obligación requiere conciliación.';
  elsif (v_plan->>'remaining_cents')::bigint<>0 then
    v_issue:='El monto supera el saldo pendiente de la compra.';
  elsif (v_plan->>'recovered_cents')::bigint<>0 then
    v_issue:='Hay adelantos propios pendientes de recuperar.';
  elsif exists (
    select 1 from jsonb_to_recordset(v_plan->'applications') a(installment_number integer,assigned_cents bigint,amount_cents bigint)
    where a.amount_cents+(select coalesce(sum(x.amount*100),0) from public.reminder_card_applications x
      where x.owner_id=p.owner_id and x.case_id=p.case_id and x.purchase_id=p.purchase_id
        and x.participant_id=p.participant_id and x.installment_number=a.installment_number)>a.assigned_cents
  ) then
    v_issue:='El abono supera el saldo de la tarjeta para la cuota.';
  end if;

  -- Incluye pagos directos manuales, históricos y recepciones ya abonadas a TC.
  select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'date',m.paid_at,'amount',m.amount,
    'route',m.route,'same_reference',lower(btrim(m.notes))=p.reference) order by m.id),'[]'::jsonb)
    into v_duplicates
    from public.reminder_shared_payments m
    where m.owner_id=p.owner_id and m.participant_id=p.participant_id and m.case_id=p.case_id
      and (m.route='direct_card' and m.card_id=p.card_id or exists (
        select 1 from public.reminder_fund_allocations f where f.owner_id=m.owner_id
          and f.payment_id=m.id and f.destination_type='card' and f.card_id=p.card_id))
      and (lower(btrim(m.notes))=p.reference or (m.paid_at=p.paid_at and m.amount=p.amount));
  return v_labels || jsonb_build_object('applications',v_plan->'applications','issue',v_issue,'duplicates',v_duplicates);
end $$;

create or replace function reminder_dot_private.direct_view(p reminder_dot_private.direct_proposals)
returns jsonb language sql stable set search_path=pg_catalog as $$
  select jsonb_build_object('id',p.id,'revision',p.revision,'status',p.status,'reference',p.reference,
    'amount',p.amount,'paid_at',p.paid_at,'payment_id',p.payment_id,'preview',p.preview)
$$;

create or replace function public.reminder_dot_submit_direct(
  p_reference text,p_case_id uuid,p_purchase_id uuid,p_participant_id uuid,p_card_id uuid,
  p_amount numeric,p_paid_at date
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
  v_owner uuid:=reminder_dot_private.dot_owner();
  v_ref text:=lower(btrim(p_reference));
  v_row reminder_dot_private.direct_proposals%rowtype;
begin
  if v_ref is null or length(v_ref) not between 1 and 160 or p_paid_at is null or not isfinite(p_paid_at)
    or p_amount is null or not (p_amount>0 and p_amount<=9999999999.99 and p_amount=trunc(p_amount,2))
    or p_case_id is null or p_purchase_id is null or p_participant_id is null or p_card_id is null then
    raise exception 'Datos de pago directo inválidos.' using errcode='22023';
  end if;
  perform public.reminder_lock_owner(v_owner);
  perform 1 from reminder_dot_private.identities where dot_id=auth.uid() and owner_id=v_owner and active for share;
  if not found then raise exception 'Acceso de Dot deshabilitado.' using errcode='42501'; end if;
  select * into v_row from reminder_dot_private.direct_proposals
    where owner_id=v_owner and card_id=p_card_id and reference=v_ref;
  if found then
    if v_row.dot_id<>auth.uid() or (v_row.case_id,v_row.purchase_id,v_row.participant_id,v_row.amount,v_row.paid_at)
      is distinct from (p_case_id,p_purchase_id,p_participant_id,p_amount,p_paid_at) then
      raise exception 'La referencia ya corresponde a otra propuesta.' using errcode='PT409';
    end if;
  else
    v_row.owner_id:=v_owner;
    v_row.card_id:=p_card_id;
    v_row.case_id:=p_case_id;
    v_row.purchase_id:=p_purchase_id;
    v_row.participant_id:=p_participant_id;
    v_row.amount:=p_amount;
    v_row.paid_at:=p_paid_at;
    v_row.reference:=v_ref;
    v_row.preview:=reminder_dot_private.direct_plan(v_row);
    if v_row.preview->>'issue' is not null then
      raise exception '%' ,v_row.preview->>'issue' using errcode='22023';
    end if;
    insert into reminder_dot_private.direct_proposals
      (owner_id,dot_id,card_id,reference,case_id,purchase_id,participant_id,amount,paid_at,preview)
    values (v_owner,auth.uid(),p_card_id,v_ref,p_case_id,p_purchase_id,p_participant_id,p_amount,p_paid_at,v_row.preview)
    returning * into v_row;
  end if;
  -- Dot recibe su reparto, sin datos de pagos anteriores ni identificadores de movimientos.
  return jsonb_build_object('proposal_id',v_row.id,'status',v_row.status,'reference',v_row.reference,
    'applications',v_row.preview->'applications');
end $$;

create or replace function public.reminder_dot_direct_list(p_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer();
begin
  return (select coalesce(jsonb_agg(reminder_dot_private.direct_view(p) order by p.created_at desc,p.id),'[]'::jsonb)
    from (select * from reminder_dot_private.direct_proposals where owner_id=v_owner
      order by created_at desc,id offset greatest(0,coalesce(p_offset,0)) limit 20) p);
end $$;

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
    v_result:=public.reminder_direct_participant_payment(v_owner,v_row.id,v_row.case_id,
      v_row.purchase_id,v_row.participant_id,v_row.card_id,v_row.amount,v_row.paid_at,v_row.reference);
    if v_result->>'status' is distinct from 'confirmed'
      or v_result->'preview'->'applications' is distinct from v_plan->'applications' then
      raise exception 'El reparto cambió durante la confirmación.' using errcode='PT409';
    end if;
  end if;
  update reminder_dot_private.direct_proposals set status=p_decision,decided_by=v_owner,decided_at=now(),
    payment_id=(v_result->>'payment_id')::uuid where id=v_row.id returning * into v_row;
  return reminder_dot_private.direct_view(v_row);
end $$;

revoke all on function reminder_dot_private.direct_plan(reminder_dot_private.direct_proposals),
  reminder_dot_private.direct_view(reminder_dot_private.direct_proposals),
  public.reminder_dot_direct_cards(),public.reminder_dot_submit_direct(text,uuid,uuid,uuid,uuid,numeric,date),
  public.reminder_dot_direct_list(integer),public.reminder_dot_direct_decide(uuid,integer,jsonb,text,boolean)
  from public,anon,authenticated,reminder_dot;
grant execute on function public.reminder_dot_direct_cards(),
  public.reminder_dot_submit_direct(text,uuid,uuid,uuid,uuid,numeric,date) to reminder_dot;
grant execute on function public.reminder_dot_direct_list(integer),
  public.reminder_dot_direct_decide(uuid,integer,jsonb,text,boolean) to authenticated;
commit;
