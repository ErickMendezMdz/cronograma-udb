-- Incremental sobre recordatorios_dot.sql y recordatorios_oportunidades.sql.
-- La instalación no habilita identidades ni crea compras.
begin;

create table if not exists reminder_dot_private.purchase_permissions (
  dot_id uuid primary key references reminder_dot_private.identities(dot_id) on delete restrict,
  active boolean not null default false
);

create table if not exists reminder_dot_private.purchase_proposals (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete restrict,
  dot_id uuid not null references reminder_dot_private.identities(dot_id) on delete restrict,
  request_id uuid not null,
  original_request jsonb not null,
  request jsonb not null,
  preview jsonb not null,
  revision integer not null default 1 check (revision>0),
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid,
  case_id uuid,
  purchase_id uuid,
  -- Conservar el vínculo aun si el flujo manual elimina la compra.
  registered_snapshot jsonb,
  unique(owner_id,request_id),
  unique(purchase_id),
  check ((status='pending')=(decided_at is null)),
  check (decided_by is not distinct from case when status='pending' then null else owner_id end),
  check ((status='approved')=(purchase_id is not null and case_id is not null and registered_snapshot is not null))
);
create index if not exists purchase_proposals_owner_idx
  on reminder_dot_private.purchase_proposals(owner_id,created_at desc,id);
alter table reminder_dot_private.purchase_permissions enable row level security;
alter table reminder_dot_private.purchase_proposals enable row level security;
revoke all on reminder_dot_private.purchase_permissions,reminder_dot_private.purchase_proposals
  from public,anon,authenticated,reminder_dot;

create or replace function reminder_dot_private.purchase_owner() returns uuid
language plpgsql stable set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.dot_owner();
begin
  if not exists(select 1 from reminder_dot_private.purchase_permissions where dot_id=auth.uid() and active) then
    raise exception 'Permiso de compras de Dot deshabilitado.' using errcode='42501';
  end if;
  return v_owner;
end $$;

-- El catálogo omite cuentas, notas, movimientos y casos cerrados.
create or replace function public.reminder_dot_purchase_catalog() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.dot_owner();
begin
  if not exists(select 1 from reminder_dot_private.purchase_permissions where dot_id=auth.uid() and active) then
    return null;
  end if;
  return jsonb_build_object(
    'cards',coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'cutDay',cut_day,'dueDay',due_day) order by name,id)
      from public.reminder_credit_cards where owner_id=v_owner and active),'[]'::jsonb),
    'cases',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'title',c.title,'caseType',c.case_type,
      'participants',coalesce((select jsonb_agg(jsonb_build_object('id',u.id,'name',u.name) order by u.display_order,u.id)
        from public.reminder_case_participants u where u.owner_id=v_owner and u.case_id=c.id),'[]'::jsonb))
      order by c.title,c.id) from public.reminder_shared_cases c where c.owner_id=v_owner and c.status='active'),'[]'::jsonb)
  );
end $$;

-- Construir el contrato del formulario manual exclusivamente con referencias verificadas.
create or replace function reminder_dot_private.purchase_plan(p_owner uuid,p_request jsonb) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare
  v_type text:=p_request->>'caseType';
  v_case uuid:=(p_request->>'caseId')::uuid;
  v_card uuid:=(p_request->>'cardId')::uuid;
  v_date date:=(p_request->>'purchaseDate')::date;
  v_amount numeric:=(p_request->>'amount')::numeric;
  v_title text;
  v_description text:=btrim(p_request->>'description');
  v_names jsonb;
  v_people jsonb;
  v_shares jsonb:=p_request->'participantAmounts';
  v_count integer;
  v_first date;
  v_purchase jsonb;
  v_calendar jsonb;
  v_card_info jsonb;
  v_duplicates jsonb;
  v_total numeric:=0;
  v_share numeric;
  v_part jsonb;
  v_person record;
  v_responsibilities jsonb:='[]';
  v_balance numeric;
begin
  if jsonb_typeof(p_request) is distinct from 'object' or
    p_request - array['caseType','caseId','title','participantNames','description','amount','purchaseDate','cardId',
      'installmentCount','firstInstallmentDate','participantAmounts'] <> '{}'::jsonb
    or v_type is null or v_type not in ('shared','installment') or not (p_request ? 'cardId')
    or jsonb_typeof(p_request->'description') is distinct from 'string' or nullif(v_description,'') is null
    or jsonb_typeof(p_request->'amount') is distinct from 'number' or v_amount<=0 or v_amount>9999999999.99
    or v_amount<>trunc(v_amount,2) or v_date is null or not isfinite(v_date)
    or (p_request->>'purchaseDate') is distinct from v_date::text then
    raise exception 'Completá modalidad, descripción, importe exacto, fecha y tarjeta o sin asignar.' using errcode='22023';
  end if;
  if v_card is not null then
    select jsonb_build_object('id',id,'name',name,'cutDay',cut_day,'dueDay',due_day) into v_card_info
      from public.reminder_credit_cards where owner_id=p_owner and id=v_card and active;
    if not found then raise exception 'Tarjeta no disponible.' using errcode='42501'; end if;
  end if;
  if v_case is not null then
    if p_request ?| array['title','participantNames'] then
      raise exception 'Elegí un caso existente o uno nuevo.' using errcode='22023';
    end if;
    select title into v_title from public.reminder_shared_cases
      where id=v_case and owner_id=p_owner and case_type=v_type and status='active';
    if not found then raise exception 'Caso incompatible, cerrado o ajeno.' using errcode='42501'; end if;
    select jsonb_agg(jsonb_build_object('id',id,'name',name) order by display_order,id) into v_people
      from public.reminder_case_participants where owner_id=p_owner and case_id=v_case;
  else
    v_title:=btrim(p_request->>'title');
    v_names:=p_request->'participantNames';
    if jsonb_typeof(p_request->'title') is distinct from 'string' or nullif(v_title,'') is null
      or jsonb_typeof(v_names) is distinct from 'array' or exists(
        select 1 from jsonb_array_elements(v_names) n where jsonb_typeof(n)<>'string') then
      raise exception 'Indicá el nombre y los responsables del nuevo caso.' using errcode='22023';
    end if;
    select jsonb_agg(jsonb_build_object('name',btrim(name)) order by pos) into v_people
      from jsonb_array_elements_text(v_names) with ordinality n(name,pos);
  end if;
  if v_people is null or exists(select 1 from jsonb_array_elements(v_people) p
    group by lower(btrim(p->>'name')) having count(*)>1 or nullif(lower(btrim(p->>'name')),'') is null) then
    raise exception 'Faltan responsables o hay nombres ambiguos. Consultá a Erick.' using errcode='22023';
  end if;

  v_purchase:=jsonb_build_object('description',v_description,'purchaseDate',v_date,'amount',v_amount,'cardId',v_card);
  if v_type='shared' then
    if p_request ?| array['installmentCount','firstInstallmentDate','participantAmounts'] then
      raise exception 'La compra compartida se divide entre todos los responsables del caso.' using errcode='22023';
    end if;
    v_calendar:=public.reminder_purchase_calendar(p_owner,v_date,v_card,null,null);
    v_purchase:=v_purchase||jsonb_build_object('calendar',v_calendar);
  else
    v_count:=(p_request->>'installmentCount')::integer;
    v_first:=(p_request->>'firstInstallmentDate')::date;
    if v_card is null or v_count is null or v_count not between 1 and 120
      or jsonb_typeof(p_request->'installmentCount') is distinct from 'number'
      or v_first is null or not isfinite(v_first) or v_first<v_date or (p_request->>'firstInstallmentDate')<>v_first::text
      or jsonb_typeof(v_shares) is distinct from (case when v_case is null then 'array' else 'object' end) then
      raise exception 'Tasa cero requiere tarjeta, cuotas, primera cuota y reparto completo.' using errcode='22023';
    end if;
    if (case when v_case is null then jsonb_array_length(v_shares)
      else (select count(*) from jsonb_object_keys(v_shares)) end)<>jsonb_array_length(v_people) then
      raise exception 'Indicá el importe de cada responsable.' using errcode='22023';
    end if;
    -- Tasa cero conserva la primera cuota y la siguiente fecha auxiliar del formulario.
    v_purchase:=v_purchase||jsonb_build_object('installmentCount',v_count,'firstInstallmentDate',v_first,
      'firstOpportunity',v_first,'secondOpportunity',public.reminder_purchase_calendar(p_owner,v_first,null,null,null)->'dates'->0);
    if v_case is not null then v_purchase:=v_purchase||jsonb_build_object('participantAmounts',v_shares); end if;
  end if;

  for v_person in select value person,ordinality-1 pos from jsonb_array_elements(v_people) with ordinality loop
    if v_type='shared' then
      v_share:=ceil(v_amount*100/jsonb_array_length(v_people))/100;
    else
      v_part:=case when v_case is null then v_shares->(v_person.pos::integer)
        else v_shares->(v_person.person->>'id') end;
      if jsonb_typeof(v_part) is distinct from 'number' then
        raise exception 'Indicá el importe de cada responsable.' using errcode='22023';
      end if;
      v_share:=v_part::numeric;
      if v_share<0 or v_share>v_amount or v_share<>trunc(v_share,2) then
        raise exception 'Reparto incompleto o inválido.' using errcode='22023';
      end if;
    end if;
    v_total:=v_total+v_share;
    v_balance:=0;
    if v_case is not null then
      -- Saldo por persona, incluyendo créditos del mismo caso. No atribuir aportes históricos a una compra.
      select coalesce(sum(s.amount),0)
        -coalesce((select sum(p.amount) from public.reminder_shared_payments p where p.owner_id=p_owner
          and p.case_id=v_case and p.participant_id=(v_person.person->>'id')::uuid and p.operation_id is null),0)
        -coalesce((select sum(a.amount) from public.reminder_obligation_applications a where a.owner_id=p_owner
          and a.case_id=v_case and a.participant_id=(v_person.person->>'id')::uuid and a.origin='confirmed' and a.reversed_at is null),0)
      into v_balance from public.reminder_purchase_shares s
        join public.reminder_shared_purchases p on p.id=s.purchase_id and p.owner_id=s.owner_id
        where s.owner_id=p_owner and p.case_id=v_case and s.participant_id=(v_person.person->>'id')::uuid;
    end if;
    v_responsibilities:=v_responsibilities||jsonb_build_array(v_person.person||jsonb_build_object(
      'amount',v_share,'pendingBefore',greatest(0,v_balance),'credit',greatest(0,-v_balance),'pendingAfter',greatest(0,v_balance+v_share)));
  end loop;
  if v_type='installment' and v_total<>v_amount then
    raise exception 'El reparto debe sumar el importe de la compra.' using errcode='22023';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'title',c.title,'description',p.description) order by p.id),'[]'::jsonb)
    into v_duplicates from public.reminder_shared_purchases p join public.reminder_shared_cases c
      on c.owner_id=p.owner_id and c.id=p.case_id
    where p.owner_id=p_owner and p.purchase_date=v_date and p.amount=v_amount
      and p.card_id is not distinct from v_card;
  return jsonb_build_object('caseId',v_case,'title',v_title,'caseType',v_type,'card',v_card_info,
    'purchase',v_purchase,'participants',v_responsibilities,'duplicates',v_duplicates);
end $$;

create or replace function reminder_dot_private.purchase_snapshot(p_owner uuid,p_purchase uuid) returns jsonb
language sql stable set search_path=pg_catalog as $$
  select jsonb_build_object('purchase',to_jsonb(p),'title',c.title,'caseType',c.case_type,
    'shares',(select jsonb_agg(jsonb_build_object('id',s.participant_id,'name',u.name,'amount',s.amount) order by s.participant_id)
      from public.reminder_purchase_shares s join public.reminder_case_participants u
        on u.id=s.participant_id and u.owner_id=s.owner_id and u.case_id=p.case_id
      where s.owner_id=p_owner and s.purchase_id=p.id))
  from public.reminder_shared_purchases p join public.reminder_shared_cases c on c.owner_id=p.owner_id and c.id=p.case_id
  where p.owner_id=p_owner and p.id=p_purchase
$$;

create or replace function reminder_dot_private.purchase_view(p_row reminder_dot_private.purchase_proposals) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_current jsonb; v_state text;
begin
  if p_row.status='approved' then
    v_current:=reminder_dot_private.purchase_snapshot(p_row.owner_id,p_row.purchase_id);
    v_state:=case when v_current is null then 'deleted'
      when v_current is distinct from p_row.registered_snapshot then 'modified' else 'verified' end;
  end if;
  return jsonb_build_object('id',p_row.id,'requestId',p_row.request_id,'revision',p_row.revision,
    'status',p_row.status,'preview',p_row.preview,'request',p_row.request,'state',v_state,
    'caseId',p_row.case_id,'purchaseId',p_row.purchase_id,'createdAt',p_row.created_at,'decidedAt',p_row.decided_at);
end $$;

-- La revisión opcional expresa una corrección. Repetir la solicitud original nunca crea otra compra.
create or replace function public.reminder_dot_purchase_submit(p_request_id uuid,p_request jsonb,p_revision integer default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
  v_owner uuid:=reminder_dot_private.purchase_owner();
  v_row reminder_dot_private.purchase_proposals%rowtype;
  v_plan jsonb;
begin
  if p_request_id is null then raise exception 'Falta la clave de la solicitud.' using errcode='22023'; end if;
  perform public.reminder_lock_owner(v_owner);
  perform 1 from reminder_dot_private.identities where dot_id=auth.uid() and owner_id=v_owner and active for share;
  if not found then raise exception 'Vínculo modificado.' using errcode='42501'; end if;
  perform 1 from reminder_dot_private.purchase_permissions where dot_id=auth.uid() and active for share;
  if not found then raise exception 'Permiso revocado.' using errcode='42501'; end if;
  select * into v_row from reminder_dot_private.purchase_proposals
    where owner_id=v_owner and request_id=p_request_id for update;
  if found then
    if v_row.dot_id<>auth.uid() then raise exception 'Solicitud ajena.' using errcode='42501'; end if;
    if (p_revision is null and v_row.original_request=p_request)
      or (p_revision in (v_row.revision,v_row.revision-1) and v_row.request=p_request) then
      return reminder_dot_private.purchase_view(v_row);
    end if;
    if v_row.status<>'pending' or p_revision is distinct from v_row.revision then
      raise exception 'La clave ya existe o la revisión cambió. Consultá la propuesta.' using errcode='PT409';
    end if;
    v_plan:=reminder_dot_private.purchase_plan(v_owner,p_request);
    update reminder_dot_private.purchase_proposals set request=p_request,preview=v_plan,
      revision=revision+1,updated_at=now() where id=v_row.id returning * into v_row;
  else
    if p_revision is not null then raise exception 'La propuesta no existe.' using errcode='PT409'; end if;
    v_plan:=reminder_dot_private.purchase_plan(v_owner,p_request);
    insert into reminder_dot_private.purchase_proposals(owner_id,dot_id,request_id,original_request,request,preview)
      values(v_owner,auth.uid(),p_request_id,p_request,p_request,v_plan) returning * into v_row;
  end if;
  return reminder_dot_private.purchase_view(v_row);
end $$;

create or replace function public.reminder_dot_purchase_list(p_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer();
begin
  return (select coalesce(jsonb_agg(reminder_dot_private.purchase_view(p) order by p.created_at desc,p.id),'[]'::jsonb)
    from (select * from reminder_dot_private.purchase_proposals where owner_id=v_owner
      order by created_at desc,id offset greatest(0,p_offset) limit 20) p);
end $$;

create or replace function public.reminder_dot_purchase_result(p_proposal_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid; v_dot uuid;
begin
  if exists(select 1 from reminder_dot_private.identities where dot_id=auth.uid()) then
    v_owner:=reminder_dot_private.purchase_owner();
    v_dot:=auth.uid();
  else
    v_owner:=reminder_dot_private.reviewer();
  end if;
  return (select reminder_dot_private.purchase_view(p) from reminder_dot_private.purchase_proposals p
    where p.owner_id=v_owner and p.id=p_proposal_id and (v_dot is null or p.dot_id=v_dot));
end $$;

create or replace function public.reminder_dot_purchase_decide(
  p_proposal_id uuid,p_revision integer,p_expected_preview jsonb,p_decision text,p_distinct boolean default false
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
  v_owner uuid:=reminder_dot_private.reviewer();
  v_row reminder_dot_private.purchase_proposals%rowtype;
  v_plan jsonb;
  v_result jsonb;
  v_case uuid;
  v_purchase uuid;
  v_snapshot jsonb;
begin
  if p_decision is null or p_decision not in ('approved','rejected') then
    raise exception 'Decisión inválida.' using errcode='22023';
  end if;
  perform public.reminder_lock_owner(v_owner);
  select * into v_row from reminder_dot_private.purchase_proposals
    where owner_id=v_owner and id=p_proposal_id for update;
  if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
  if v_row.revision is distinct from p_revision or v_row.preview is distinct from p_expected_preview then
    raise exception 'La revisión cambió. Volvé a consultar la propuesta.' using errcode='PT409';
  end if;
  if v_row.status=p_decision then return reminder_dot_private.purchase_view(v_row); end if;
  if v_row.status<>'pending' then raise exception 'La propuesta ya fue resuelta.' using errcode='PT409'; end if;

  if p_decision='approved' then
    perform 1 from reminder_dot_private.identities i join reminder_dot_private.purchase_permissions a on a.dot_id=i.dot_id
      where i.dot_id=v_row.dot_id and i.owner_id=v_owner and i.active and a.active for share of i,a;
    if not found then raise exception 'Permiso de compras revocado.' using errcode='42501'; end if;
    v_plan:=reminder_dot_private.purchase_plan(v_owner,v_row.request);
    if v_plan is distinct from v_row.preview then
      update reminder_dot_private.purchase_proposals set revision=revision+1,preview=v_plan,updated_at=now()
        where id=v_row.id returning * into v_row;
      return reminder_dot_private.purchase_view(v_row)||'{"status":"review_required"}'::jsonb;
    end if;
    if jsonb_array_length(v_plan->'duplicates')>0 and p_distinct is not true then
      raise exception 'Hay compras similares. Confirmá que es una compra distinta.' using errcode='PT409';
    end if;
    v_case:=(v_plan->>'caseId')::uuid;
    if v_case is null then
      v_result:=public.reminder_manage_setup(v_owner,'create_case',jsonb_build_object(
        'title',v_plan->>'title','caseType',v_plan->>'caseType','notes','','participantNames',v_row.request->'participantNames',
        'participantAmounts',v_row.request->'participantAmounts','purchase',v_plan->'purchase'));
      v_case:=(v_result->>'id')::uuid;
      -- El caso recién creado tiene exactamente una compra, bajo el bloqueo del propietario.
      select id into strict v_purchase from public.reminder_shared_purchases where owner_id=v_owner and case_id=v_case;
    else
      v_result:=public.reminder_manage_setup(v_owner,'add_purchase',jsonb_build_object('caseId',v_case,'purchase',v_plan->'purchase'));
      v_purchase:=(v_result->>'id')::uuid;
    end if;
    v_snapshot:=reminder_dot_private.purchase_snapshot(v_owner,v_purchase);
    if v_snapshot is null or (v_snapshot->'purchase'->>'case_id')::uuid is distinct from v_case
      or v_snapshot->'purchase'->'amount' is distinct from v_plan->'purchase'->'amount'
      or v_snapshot->'purchase'->'card_id' is distinct from v_plan->'purchase'->'cardId'
      or v_snapshot->'purchase'->'purchase_date' is distinct from v_plan->'purchase'->'purchaseDate'
      or v_snapshot->'purchase'->'description' is distinct from v_plan->'purchase'->'description'
      or v_snapshot->'purchase'->'opportunities' is distinct from coalesce(v_plan->'purchase'->'calendar'->'dates','null'::jsonb)
      or v_snapshot->'purchase'->'installment_count' is distinct from coalesce(v_plan->'purchase'->'installmentCount','1'::jsonb)
      or v_snapshot->'purchase'->'first_installment_date' is distinct from coalesce(v_plan->'purchase'->'firstInstallmentDate','null'::jsonb)
      or jsonb_array_length(v_snapshot->'shares') is distinct from jsonb_array_length(v_plan->'participants')
      or exists(select 1 from jsonb_array_elements(v_plan->'participants') expected
        where not exists(select 1 from jsonb_array_elements(v_snapshot->'shares') actual
          where actual->'name'=expected->'name' and actual->'amount'=expected->'amount'
          and (v_plan->>'caseId' is null or actual->'id'=expected->'id'))) then
      raise exception 'No se pudo verificar el registro de la compra.' using errcode='PT409';
    end if;
  end if;
  update reminder_dot_private.purchase_proposals set status=p_decision,decided_by=v_owner,decided_at=now(),updated_at=now(),
    case_id=v_case,purchase_id=v_purchase,registered_snapshot=v_snapshot where id=v_row.id returning * into v_row;
  return reminder_dot_private.purchase_view(v_row);
end $$;

revoke all on function reminder_dot_private.purchase_owner(),reminder_dot_private.purchase_plan(uuid,jsonb),
  reminder_dot_private.purchase_snapshot(uuid,uuid),reminder_dot_private.purchase_view(reminder_dot_private.purchase_proposals)
  from public,anon,authenticated,reminder_dot;
revoke all on function public.reminder_dot_purchase_catalog(),public.reminder_dot_purchase_submit(uuid,jsonb,integer),
  public.reminder_dot_purchase_list(integer),public.reminder_dot_purchase_result(uuid),
  public.reminder_dot_purchase_decide(uuid,integer,jsonb,text,boolean) from public,anon,authenticated,reminder_dot;
grant execute on function public.reminder_dot_purchase_catalog(),public.reminder_dot_purchase_submit(uuid,jsonb,integer) to reminder_dot;
grant execute on function public.reminder_dot_purchase_result(uuid) to reminder_dot,authenticated;
grant execute on function public.reminder_dot_purchase_list(integer),public.reminder_dot_purchase_decide(uuid,integer,jsonb,text,boolean) to authenticated;
notify pgrst,'reload schema';
commit;
