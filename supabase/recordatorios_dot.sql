-- Integración Dot. Aplicar después de recordatorios_transicion.sql, solo con autorización.
-- La vinculación y habilitación del Auth Hook son pasos separados; no hay cuentas ni movimientos aquí.
begin;
do $$ begin
 if not exists(select 1 from pg_roles where rolname='reminder_dot') then
  create role reminder_dot nologin noinherit nosuperuser nocreatedb nocreaterole nobypassrls;
 end if;
 if exists(select 1 from pg_roles where rolname='reminder_dot' and (rolcanlogin or rolinherit or rolsuper or rolcreaterole or rolcreatedb or rolbypassrls))
 or pg_has_role('reminder_dot','authenticated','MEMBER') or pg_has_role('reminder_dot','service_role','MEMBER')
 or pg_has_role('reminder_dot','anon','MEMBER') then raise exception 'El rol reminder_dot no es restringido'; end if;
end $$;
grant reminder_dot to authenticator;
grant usage on schema public to reminder_dot;
create schema if not exists reminder_dot_private;
revoke all on schema reminder_dot_private from public,anon,authenticated,reminder_dot;
grant usage on schema reminder_dot_private to authenticated,supabase_auth_admin;
create table if not exists reminder_dot_private.identities (
 dot_id uuid primary key references auth.users(id) on delete restrict,
 owner_id uuid not null references auth.users(id) on delete restrict,
 active boolean not null default true,
 check(dot_id<>owner_id)
);
create table if not exists reminder_dot_private.proposals (
 id uuid primary key default gen_random_uuid(),
 owner_id uuid not null references auth.users(id) on delete restrict,
 dot_id uuid not null references reminder_dot_private.identities(dot_id) on delete restrict,
 account_id uuid not null,
 deposit_reference text not null check(length(deposit_reference) between 1 and 160),
 email_message_id text check(email_message_id is null or length(email_message_id) between 1 and 300),
 original_request jsonb not null,
 request jsonb not null,
 revision integer not null default 1 check(revision>0),
 status text not null default 'pending' check(status in ('pending','approved','rejected','linked')),
 receipt_id uuid references public.reminder_payment_receipts(id) on delete restrict,
 legacy_payment_id uuid,
 resolution_note text,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(owner_id,account_id,deposit_reference),
 check((status='approved' and receipt_id is not null and legacy_payment_id is null) or
       (status='linked' and (receipt_id is not null)<>(legacy_payment_id is not null)) or
       (status in ('pending','rejected') and receipt_id is null and legacy_payment_id is null))
);
create unique index if not exists reminder_dot_receipt_unique on reminder_dot_private.proposals(receipt_id) where receipt_id is not null;
create unique index if not exists reminder_dot_legacy_unique on reminder_dot_private.proposals(legacy_payment_id) where legacy_payment_id is not null;
create index if not exists reminder_dot_owner_status_idx on reminder_dot_private.proposals(owner_id,status,created_at desc,id);
alter table reminder_dot_private.identities enable row level security;
alter table reminder_dot_private.proposals enable row level security;
revoke all on all tables in schema reminder_dot_private from public,anon,authenticated,reminder_dot;
grant select on reminder_dot_private.identities to supabase_auth_admin;
drop policy if exists reminder_dot_auth_hook_read on reminder_dot_private.identities;
create policy reminder_dot_auth_hook_read on reminder_dot_private.identities for select to supabase_auth_admin using(true);

-- La cuenta deshabilitada sigue recibiendo el rol restringido, nunca authenticated.
create or replace function public.reminder_dot_access_token_hook(event jsonb) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
begin
 if exists(select 1 from reminder_dot_private.identities where dot_id=(event->>'user_id')::uuid) then
  return jsonb_set(event,'{claims,role}',to_jsonb('reminder_dot'::text));
 end if;
 return event;
end $$;
revoke all on function public.reminder_dot_access_token_hook(jsonb) from public,anon,authenticated,reminder_dot;
grant usage on schema public to supabase_auth_admin;
grant execute on function public.reminder_dot_access_token_hook(jsonb) to supabase_auth_admin;

create or replace function reminder_dot_private.dot_owner() returns uuid
language plpgsql stable set search_path=pg_catalog as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from reminder_dot_private.identities where dot_id=auth.uid() and active;
 if v_owner is null then raise exception 'Acceso de Dot no habilitado.' using errcode='42501'; end if;
 return v_owner;
end $$;
create or replace function reminder_dot_private.reviewer() returns uuid
language plpgsql stable set search_path=pg_catalog as $$
declare v_owner uuid:=auth.uid();
begin
 if v_owner is null or not exists(select 1 from reminder_dot_private.identities where owner_id=v_owner)
 or exists(select 1 from reminder_dot_private.identities where dot_id=v_owner) then
  raise exception 'Solo el propietario autorizado revisa propuestas.' using errcode='42501'; end if;
 return v_owner;
end $$;

-- Extraer el normalizador existente conserva exactamente el cálculo y contrato manual.
create or replace function reminder_dot_private.normalize_receipt(
  p_owner_id uuid, p_account_id uuid, p_payer_name text, p_amount numeric,
  p_received_at date, p_notes text, p_targets jsonb
) returns jsonb language plpgsql stable set search_path = pg_catalog as $$
declare
  v_targets jsonb;
  v_total numeric;
begin
  if p_account_id is null or length(btrim(coalesce(p_payer_name, ''))) = 0
    or p_received_at is null or not isfinite(p_received_at) then
    raise exception 'Faltan datos de la recepción.' using errcode = '22023';
  end if;
  if p_amount is null or not (p_amount > 0 and p_amount <= 9999999999.99 and p_amount = trunc(p_amount, 2)) then
    raise exception 'El importe debe ser positivo y exacto en centavos.' using errcode = '22023';
  end if;
  if p_targets is null or jsonb_typeof(p_targets) <> 'array' then
    raise exception 'Los destinos deben ser un arreglo.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_targets) t(value)
    where jsonb_typeof(value) <> 'object') then
    raise exception 'Destino inválido.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_targets) t(value)
    where (value - array['case_id','purchase_id','participant_id','amount']) <> '{}'::jsonb
      or jsonb_typeof(value->'amount') is distinct from 'number') then
    raise exception 'Cada destino debe indicar caso, compra, participante e importe; el servidor elige las cuotas.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_to_recordset(p_targets) t(case_id uuid, purchase_id uuid, participant_id uuid, amount numeric)
    where case_id is null or purchase_id is null or participant_id is null
      or amount is null or not (amount > 0 and amount <= 9999999999.99 and amount = trunc(amount, 2))) then
    raise exception 'Destino o importe inválido.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_to_recordset(p_targets) t(case_id uuid, purchase_id uuid, participant_id uuid)
    group by case_id, purchase_id, participant_id having count(*) > 1) then
    raise exception 'Indicá un solo importe por compra y participante.' using errcode = '22023';
  end if;
  select coalesce(sum(amount), 0), coalesce(jsonb_agg(jsonb_build_object(
    'case_id', case_id, 'purchase_id', purchase_id, 'participant_id', participant_id,
    'amount_cents', (amount * 100)::bigint) order by case_id, purchase_id, participant_id), '[]'::jsonb)
    into v_total, v_targets
    from jsonb_to_recordset(p_targets) t(case_id uuid, purchase_id uuid, participant_id uuid, amount numeric);
  if v_total > p_amount then
    raise exception 'Los importes solicitados superan la recepción.' using errcode = '22023';
  end if;
  return jsonb_build_object('owner_id', p_owner_id, 'account_id', p_account_id,
    'payer_name', btrim(p_payer_name), 'amount_cents', (p_amount * 100)::bigint,
    'received_at', p_received_at, 'notes', btrim(coalesce(p_notes, '')), 'targets', v_targets);
end;
$$;

create or replace function public.reminder_receipt_request(p_owner_id uuid,p_account_id uuid,p_payer_name text,p_amount numeric,p_received_at date,p_notes text,p_targets jsonb)
returns jsonb language plpgsql stable set search_path=pg_catalog as $$
begin
 if auth.uid() is null or p_owner_id is distinct from auth.uid() then
  raise exception 'La sesión no corresponde al propietario de la recepción.' using errcode='42501';
 end if;
 return reminder_dot_private.normalize_receipt(p_owner_id,p_account_id,p_payer_name,p_amount,p_received_at,p_notes,p_targets);
end $$;
revoke all on function public.reminder_receipt_request(uuid,uuid,text,numeric,date,text,jsonb) from public,anon,authenticated,reminder_dot;

-- La lectura financiera compartida continúa aplicando RLS en el flujo manual (security invoker).
create or replace function reminder_dot_private.financial_snapshot(p_owner_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog as $$
 select jsonb_build_object(
 'coverage',coalesce((select jsonb_agg(to_jsonb(t)) from (
   select case_id,purchase_id,participant_id,installment_number,
     sum(received_cents) received_cents,sum(historical_received_cents) historical_received_cents,
     sum(card_cents) card_cents,sum(historical_card_cents) historical_card_cents
   from (
     select case_id,purchase_id,participant_id,installment_number,sum(amount*100) received_cents,
       coalesce(sum(amount*100) filter(where origin='historical_reconstructed'),0) historical_received_cents,0 card_cents,0 historical_card_cents
       from public.reminder_obligation_applications where owner_id=p_owner_id and reversed_at is null group by 1,2,3,4
     union all
     select case_id,purchase_id,participant_id,installment_number,0,0,sum(amount*100),
       coalesce(sum(amount*100) filter(where origin='historical_reconstructed'),0)
       from public.reminder_card_applications where owner_id=p_owner_id group by 1,2,3,4
   ) q group by 1,2,3,4) t),'[]'::jsonb),
 'managed',coalesce((select jsonb_agg(to_jsonb(t)) from (
   select case_id,participant_id,sum(paid_cents) paid_cents,sum(card_cents) card_cents,
     sum(payment_card_cents) payment_card_cents,sum(recovered_cents) recovered_cents
   from (
     select case_id,participant_id,coalesce(sum(amount*100) filter(where reversed_at is null),0) paid_cents,0 card_cents,0 payment_card_cents,0 recovered_cents
       from public.reminder_obligation_applications where owner_id=p_owner_id and origin='confirmed' group by 1,2
     union all
     select case_id,participant_id,0,sum(amount*100),
       coalesce(sum(amount*100) filter(where source_type='payment'),0),0 from public.reminder_card_applications where owner_id=p_owner_id and origin='confirmed' group by 1,2
     union all
     select case_id,participant_id,0,0,0,sum(amount*100) from public.reminder_fund_allocations where owner_id=p_owner_id and destination_type='recovery' and reversed_at is null group by 1,2
   ) q group by 1,2) t),'[]'::jsonb),
 'legacy_paid',coalesce((select jsonb_agg(to_jsonb(t)) from (
   select case_id,participant_id,sum(amount) amount from public.reminder_shared_payments
     where owner_id=p_owner_id and operation_id is null group by 1,2) t),'[]'::jsonb),
 'legacy_destinations',coalesce((select jsonb_agg(to_jsonb(t)) from (
   select f.case_id,p.participant_id,f.destination_type,f.card_id,sum(f.amount) amount
     from public.reminder_fund_allocations f join public.reminder_shared_payments p on p.id=f.payment_id and p.owner_id=f.owner_id
     where f.owner_id=p_owner_id and f.operation_id is null group by 1,2,3,4) t),'[]'::jsonb),
 'issues',coalesce((select jsonb_agg(to_jsonb(t)) from (
    select p.case_id,p.participant_id,p.id source_id,'Aporte sin atribución completa o crédito excedente' reason
      from public.reminder_shared_payments p where p.owner_id=p_owner_id and p.operation_id is null
      and p.amount<>(select coalesce(sum(a.amount),0) from public.reminder_obligation_applications a where a.owner_id=p_owner_id and a.payment_id=p.id and a.reversed_at is null)
    union all select p.case_id,p.participant_id,f.id,'Abono histórico sin cobertura íntegra o excedente por tarjeta'
      from public.reminder_fund_allocations f join public.reminder_shared_payments p on p.id=f.payment_id
      where f.owner_id=p_owner_id and p.owner_id=p_owner_id and f.source_type='legacy' and f.destination_type='card'
      and f.amount<>(select coalesce(sum(a.amount),0) from public.reminder_card_applications a where a.owner_id=p_owner_id and a.fund_allocation_id=f.id)
 ) t),'[]'::jsonb))

$$;

create or replace function public.reminder_financial_snapshot(p_owner_id uuid) returns jsonb
language sql stable security invoker set search_path=pg_catalog as $$
 select reminder_dot_private.financial_snapshot(p_owner_id) where p_owner_id=auth.uid()
$$;
revoke all on function public.reminder_financial_snapshot(uuid) from public,anon,authenticated,reminder_dot;
grant execute on function public.reminder_financial_snapshot(uuid) to authenticated;

-- Solo datos para calcular obligaciones, sin historial individual, notas ni metadatos bancarios.
create or replace function public.reminder_dot_snapshot() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.dot_owner(); v_fin jsonb;
begin
 v_fin:=reminder_dot_private.financial_snapshot(v_owner);
 return jsonb_build_object(
 'accounts',coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'active',active) order by name,id) from public.reminder_savings_accounts where owner_id=v_owner and active),'[]'::jsonb),
 'cases',coalesce((select jsonb_agg(jsonb_build_object('id',id,'title',title,'case_type',case_type,'status',status,'created_at',created_at) order by created_at desc,id) from public.reminder_shared_cases where owner_id=v_owner and status='active'),'[]'::jsonb),
 'participants',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'case_id',p.case_id,'name',p.name,'is_owner',p.is_owner) order by p.display_order,p.id) from public.reminder_case_participants p join public.reminder_shared_cases c on c.id=p.case_id and c.owner_id=p.owner_id where p.owner_id=v_owner and c.status='active'),'[]'::jsonb),
 'purchases',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'case_id',p.case_id,'description',p.description,'purchase_date',p.purchase_date,'amount',p.amount,'first_opportunity',p.first_opportunity,'second_opportunity',p.second_opportunity,'installment_count',p.installment_count,'first_installment_date',p.first_installment_date) order by p.purchase_date desc,p.id) from public.reminder_shared_purchases p join public.reminder_shared_cases c on c.id=p.case_id and c.owner_id=p.owner_id where p.owner_id=v_owner and c.status='active'),'[]'::jsonb),
 'shares',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'purchase_id',s.purchase_id,'participant_id',s.participant_id,'amount',s.amount) order by s.id) from public.reminder_purchase_shares s join public.reminder_shared_purchases p on p.id=s.purchase_id and p.owner_id=s.owner_id join public.reminder_shared_cases c on c.id=p.case_id and c.owner_id=p.owner_id where s.owner_id=v_owner and c.status='active'),'[]'::jsonb),
 'financial',jsonb_build_object(
   'legacy_paid',coalesce((select jsonb_agg(x) from jsonb_array_elements(v_fin->'legacy_paid') x join public.reminder_shared_cases c on c.id=(x->>'case_id')::uuid and c.owner_id=v_owner and c.status='active'),'[]'::jsonb),
   'coverage',coalesce((select jsonb_agg(x - 'card_cents' - 'historical_card_cents') from jsonb_array_elements(v_fin->'coverage') x join public.reminder_shared_cases c on c.id=(x->>'case_id')::uuid and c.owner_id=v_owner and c.status='active'),'[]'::jsonb),
   'managed',coalesce((select jsonb_agg(jsonb_build_object('case_id',x->>'case_id','participant_id',x->>'participant_id','paid_cents',x->'paid_cents')) from jsonb_array_elements(v_fin->'managed') x join public.reminder_shared_cases c on c.id=(x->>'case_id')::uuid and c.owner_id=v_owner and c.status='active'),'[]'::jsonb),
   'issues',coalesce((select jsonb_agg(distinct jsonb_build_object('case_id',x->>'case_id','participant_id',x->>'participant_id','reason','Requiere conciliación')) from jsonb_array_elements(v_fin->'issues') x join public.reminder_shared_cases c on c.id=(x->>'case_id')::uuid and c.owner_id=v_owner and c.status='active'),'[]'::jsonb)
 ));
end $$;

-- Convertir el formato normalizado de la solicitud al contrato público sin recalcular dinero.
create or replace function reminder_dot_private.targets(p_request jsonb) returns jsonb
language sql immutable set search_path=pg_catalog as $$
 select coalesce(jsonb_agg(jsonb_build_object('case_id',x.case_id,'purchase_id',x.purchase_id,'participant_id',x.participant_id,'amount',x.amount_cents/100.0) order by x.case_id,x.purchase_id,x.participant_id),'[]'::jsonb)
 from jsonb_to_recordset(p_request->'targets') x(case_id uuid,purchase_id uuid,participant_id uuid,amount_cents bigint)
$$;

create or replace function reminder_dot_private.proposal_view(p_row reminder_dot_private.proposals) returns jsonb
language sql stable set search_path=pg_catalog as $$
 select jsonb_build_object('id',p_row.id,'reference',p_row.deposit_reference,'email_message_id',p_row.email_message_id,
 'status',p_row.status,'revision',p_row.revision,'created_at',p_row.created_at,'updated_at',p_row.updated_at,
 'receipt_id',p_row.receipt_id,'legacy_payment_id',p_row.legacy_payment_id,'resolution_note',p_row.resolution_note,
 'request',jsonb_build_object('p_account_id',p_row.request->>'account_id','p_payer_name',p_row.request->>'payer_name','p_amount',(p_row.request->>'amount_cents')::bigint/100.0,'p_received_at',p_row.request->>'received_at','p_notes',p_row.request->>'notes','p_targets',reminder_dot_private.targets(p_row.request)))
$$;

create or replace function reminder_dot_private.validate_request(p_owner uuid,p_account uuid,p_payer text,p_amount numeric,p_date date,p_notes text,p_targets jsonb) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_request jsonb;
begin
 if length(coalesce(p_payer,''))>200 or length(coalesce(p_notes,''))>1000 then raise exception 'Texto demasiado largo.' using errcode='22023'; end if;
 v_request:=reminder_dot_private.normalize_receipt(p_owner,p_account,p_payer,p_amount,p_date,p_notes,p_targets);
 if jsonb_array_length(v_request->'targets')>50 then raise exception 'Demasiados destinos.' using errcode='22023'; end if;
 if not exists(select 1 from public.reminder_savings_accounts where id=p_account and owner_id=p_owner and active) then raise exception 'Cuenta no disponible.' using errcode='42501'; end if;
 if exists(select 1 from jsonb_to_recordset(v_request->'targets') x(case_id uuid)
  where not exists(select 1 from public.reminder_shared_cases c where c.id=x.case_id and c.owner_id=p_owner and c.status='active')) then raise exception 'Caso no disponible.' using errcode='42501'; end if;
 -- El plan existente comprueba la coherencia de las referencias. La conciliación pendiente puede quedar como borrador.
 perform public.reminder_receipt_plan(v_request);
 return v_request;
end $$;

create or replace function public.reminder_dot_submit(p_reference text,p_email_message_id text,p_account_id uuid,p_payer_name text,p_amount numeric,p_received_at date,p_notes text,p_targets jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.dot_owner(); v_ref text:=lower(btrim(p_reference)); v_email text:=nullif(btrim(p_email_message_id),''); v_request jsonb; v_row reminder_dot_private.proposals%rowtype;
begin
 if v_ref is null or length(v_ref) not between 1 and 160 or length(coalesce(v_email,''))>300 then raise exception 'Referencia de depósito inválida.' using errcode='22023'; end if;
 perform public.reminder_lock_owner(v_owner);
 -- Primero normalizar y buscar para que un reintento de una propuesta ya aprobada funcione aunque cambie el saldo.
 v_request:=reminder_dot_private.normalize_receipt(v_owner,p_account_id,p_payer_name,p_amount,p_received_at,p_notes,p_targets);
 select * into v_row from reminder_dot_private.proposals where owner_id=v_owner and account_id=p_account_id and deposit_reference=v_ref;
 if found then
  if v_row.dot_id<>auth.uid() or v_row.original_request is distinct from v_request then raise exception 'Referencia ya registrada con otros datos.' using errcode='PT409'; end if;
  return jsonb_build_object('proposal_id',v_row.id,'status',v_row.status,'reference',v_ref);
 end if;
 v_request:=reminder_dot_private.validate_request(v_owner,p_account_id,p_payer_name,p_amount,p_received_at,p_notes,p_targets);
 insert into reminder_dot_private.proposals(owner_id,dot_id,account_id,deposit_reference,email_message_id,original_request,request)
 values(v_owner,auth.uid(),p_account_id,v_ref,v_email,v_request,v_request) returning * into v_row;
 return jsonb_build_object('proposal_id',v_row.id,'status',v_row.status,'reference',v_ref);
end $$;

create or replace function public.reminder_dot_list(p_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer();
begin
 return (select coalesce(jsonb_agg(reminder_dot_private.proposal_view(p) order by p.created_at desc,p.id),'[]'::jsonb) from
 (select * from reminder_dot_private.proposals where owner_id=v_owner order by created_at desc,id offset greatest(0,coalesce(p_offset,0)) limit 20) p);
end $$;

-- Comparación conservadora con movimientos manuales sin referencia bancaria.
create or replace function reminder_dot_private.duplicate_candidates(p_row reminder_dot_private.proposals) returns jsonb
language sql stable set search_path=pg_catalog as $$
 select coalesce(jsonb_agg(jsonb_build_object('kind',kind,'id',id,'payer',payer,'amount',amount,'date',received_at,'linked',linked) order by kind,id),'[]'::jsonb) from (
 select 'receipt'::text kind,r.id,r.payer_name payer,r.amount,r.received_at,exists(select 1 from reminder_dot_private.proposals q where q.receipt_id=r.id) linked
 from public.reminder_payment_receipts r where r.owner_id=p_row.owner_id and r.account_id=p_row.account_id and r.amount=(p_row.request->>'amount_cents')::bigint/100.0 and r.received_at=(p_row.request->>'received_at')::date
 union all
 select 'legacy',p.id,u.name,p.amount,p.paid_at,exists(select 1 from reminder_dot_private.proposals q where q.legacy_payment_id=p.id)
 from public.reminder_shared_payments p join public.reminder_case_participants u on u.id=p.participant_id and u.owner_id=p.owner_id
 where p.owner_id=p_row.owner_id and p.account_id=p_row.account_id and p.operation_id is null and p.route='account' and p.amount=(p_row.request->>'amount_cents')::bigint/100.0 and p.paid_at=(p_row.request->>'received_at')::date
 ) x
$$;

create or replace function public.reminder_dot_review(p_proposal_id uuid,p_revision integer,p_payer_name text,p_amount numeric,p_received_at date,p_notes text,p_targets jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype; v_request jsonb;
begin
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 v_request:=reminder_dot_private.validate_request(v_owner,v_row.account_id,p_payer_name,p_amount,p_received_at,p_notes,p_targets);
 if v_request is distinct from v_row.request then
  update reminder_dot_private.proposals set request=v_request,revision=revision+1,updated_at=now() where id=v_row.id returning * into v_row;
 end if;
 return jsonb_build_object('proposal',reminder_dot_private.proposal_view(v_row),'preview',public.reminder_receipt_plan(v_row.request),'duplicates',reminder_dot_private.duplicate_candidates(v_row));
end $$;

create or replace function public.reminder_dot_approve(p_proposal_id uuid,p_revision integer,p_expected_preview jsonb,p_reviewed_duplicates jsonb,p_distinct_deposit boolean default false) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype; v_duplicates jsonb; v_result jsonb;
begin
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.status='approved' then return jsonb_build_object('status','confirmed','receipt_id',v_row.receipt_id); end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 -- Todas las escrituras actuales usan el mismo bloqueo por propietario. Revisión de duplicados bajo ese bloqueo.
 v_duplicates:=reminder_dot_private.duplicate_candidates(v_row);
 if v_duplicates is distinct from p_reviewed_duplicates or (jsonb_array_length(v_duplicates)>0 and p_distinct_deposit is distinct from true) then
  return jsonb_build_object('status','duplicate_review_required','duplicates',v_duplicates);
 end if;
 perform reminder_dot_private.validate_request(v_owner,v_row.account_id,v_row.request->>'payer_name',(v_row.request->>'amount_cents')::bigint/100.0,(v_row.request->>'received_at')::date,v_row.request->>'notes',reminder_dot_private.targets(v_row.request));
 v_result:=public.reminder_confirm_receipt(v_owner,v_row.id,v_row.account_id,v_row.request->>'payer_name',(v_row.request->>'amount_cents')::bigint/100.0,
  (v_row.request->>'received_at')::date,v_row.request->>'notes',reminder_dot_private.targets(v_row.request),p_expected_preview);
 if v_result->>'status'='confirmed' then
  update reminder_dot_private.proposals set status='approved',receipt_id=(v_result->>'receipt_id')::uuid,updated_at=now(),
   resolution_note=case when jsonb_array_length(v_duplicates)>0 then 'Propietario confirmó depósito distinto tras revisar coincidencias' else null end where id=v_row.id;
 end if;
 return v_result;
end $$;

create or replace function public.reminder_dot_reject(p_proposal_id uuid,p_revision integer,p_reason text) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype;
begin
 if length(btrim(coalesce(p_reason,''))) not between 1 and 1000 then raise exception 'Indicá el motivo del rechazo.' using errcode='22023'; end if;
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.status='rejected' then return reminder_dot_private.proposal_view(v_row); end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 update reminder_dot_private.proposals set status='rejected',resolution_note=btrim(p_reason),updated_at=now() where id=v_row.id returning * into v_row;
 return reminder_dot_private.proposal_view(v_row);
end $$;

-- Registrar una referencia sobre un movimiento ya existente en lugar de crear otro ingreso.
create or replace function public.reminder_dot_link(p_proposal_id uuid,p_revision integer,p_kind text,p_movement_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype; v_candidates jsonb;
begin
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.status='linked' and (v_row.receipt_id=p_movement_id or v_row.legacy_payment_id=p_movement_id) then return reminder_dot_private.proposal_view(v_row); end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 v_candidates:=reminder_dot_private.duplicate_candidates(v_row);
 if not exists(select 1 from jsonb_to_recordset(v_candidates) x(kind text,id uuid,linked boolean) where x.kind=p_kind and x.id=p_movement_id and not x.linked) then
  raise exception 'Movimiento inexistente, ajeno, distinto o ya vinculado.' using errcode='42501'; end if;
 update reminder_dot_private.proposals set status='linked',receipt_id=case when p_kind='receipt' then p_movement_id end,
 legacy_payment_id=case when p_kind='legacy' then p_movement_id end,resolution_note='Propietario vinculó el depósito a un movimiento existente',updated_at=now()
 where id=v_row.id returning * into v_row;
 return reminder_dot_private.proposal_view(v_row);
end $$;

revoke all on all functions in schema reminder_dot_private from public,anon,authenticated,reminder_dot;
grant execute on function reminder_dot_private.financial_snapshot(uuid) to authenticated;
revoke all on function public.reminder_dot_snapshot(),public.reminder_dot_submit(text,text,uuid,text,numeric,date,text,jsonb),
 public.reminder_dot_list(integer),public.reminder_dot_review(uuid,integer,text,numeric,date,text,jsonb),
 public.reminder_dot_approve(uuid,integer,jsonb,jsonb,boolean),public.reminder_dot_reject(uuid,integer,text),public.reminder_dot_link(uuid,integer,text,uuid)
 from public,anon,authenticated,reminder_dot;
grant execute on function public.reminder_dot_snapshot(),public.reminder_dot_submit(text,text,uuid,text,numeric,date,text,jsonb) to reminder_dot;
grant execute on function public.reminder_dot_list(integer),public.reminder_dot_review(uuid,integer,text,numeric,date,text,jsonb),
 public.reminder_dot_approve(uuid,integer,jsonb,jsonb,boolean),public.reminder_dot_reject(uuid,integer,text),public.reminder_dot_link(uuid,integer,text,uuid) to authenticated;
-- No alterar privilegios de otros módulos: bloquear instalación si existen accesos efectivos inesperados.
do $$
begin
 if exists(select 1 from pg_class where relnamespace='public'::regnamespace and relkind in ('r','p','v','m','f') and
   (has_table_privilege('reminder_dot',oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') or has_any_column_privilege('reminder_dot',oid,'SELECT,INSERT,UPDATE,REFERENCES'))) then
  raise exception 'El rol Dot tiene permisos directos sobre relaciones públicas; revisar antes de habilitar.';
 end if;
 if exists(select 1 from pg_proc where pronamespace='public'::regnamespace and proname like 'reminder\_%' escape '\' and proname not in ('reminder_dot_snapshot','reminder_dot_submit') and has_function_privilege('reminder_dot',oid,'EXECUTE')) then
  raise exception 'El rol Dot tiene permisos de ejecutar otras RPC de Recordatorios.';
 end if;
 -- Los dos helpers del salón solo responden si el propio correo está autorizado; no son operaciones financieras.
 if exists(select 1 from pg_proc where pronamespace='public'::regnamespace and prosecdef and prorettype<>'trigger'::regtype
  and proname not in ('reminder_dot_snapshot','reminder_dot_submit','is_pretty_salon_team_member','is_pretty_salon_owner') and has_function_privilege('reminder_dot',oid,'EXECUTE')) then
  raise exception 'El rol Dot tiene acceso a una función pública privilegiada adicional; revisar antes de habilitar.';
 end if;
end $$;
commit;
