-- Depende de pretty_salon.sql, pretty_salon_settlements.sql y recordatorios_dot.sql.
-- No habilita cuentas ni registra movimientos.
begin;
create table if not exists reminder_dot_private.salon_permissions (
  dot_id uuid primary key references reminder_dot_private.identities(dot_id) on delete restrict,
  active boolean not null default false
);
create table if not exists reminder_dot_private.salon_operations (
  dot_id uuid not null references reminder_dot_private.identities(dot_id) on delete restrict,
  operation_id uuid not null,
  owner_id uuid not null references auth.users(id) on delete restrict,
  request jsonb not null,
  preview jsonb not null,
  result jsonb not null,
  created_at timestamptz not null default now(),
  primary key(dot_id,operation_id)
);
alter table reminder_dot_private.salon_permissions enable row level security;
alter table reminder_dot_private.salon_operations enable row level security;
revoke all on reminder_dot_private.salon_permissions, reminder_dot_private.salon_operations from public,anon,authenticated,reminder_dot;

create or replace function reminder_dot_private.salon_owner() returns uuid
language plpgsql stable set search_path=pg_catalog as $$
declare v_owner uuid;
begin
  select i.owner_id into v_owner
  from reminder_dot_private.identities i
  join reminder_dot_private.salon_permissions p on p.dot_id=i.dot_id and p.active
  join auth.users u on u.id=i.owner_id
  join public.pretty_salon_team_members m on lower(m.email)=lower(u.email) and m.role='owner'
  where i.dot_id=auth.uid();
  if v_owner is null then raise exception 'Acceso Dot a Pretty Salon deshabilitado.' using errcode='42501'; end if;
  return v_owner;
end $$;

-- El salón es compartido por sus miembros registrados. Nunca incorporar al propio Dot.
create or replace function reminder_dot_private.salon_members() returns setof uuid
language sql stable set search_path=pg_catalog as $$
  select u.id from auth.users u
  where exists(select 1 from public.pretty_salon_team_members m where lower(m.email)=lower(u.email))
    and not exists(select 1 from reminder_dot_private.identities i where i.dot_id=u.id)
$$;

create or replace function reminder_dot_private.salon_pending_expenses() returns numeric
language sql stable set search_path=pg_catalog as $$
  select greatest(0,
    coalesce((select sum(amount) from public.pretty_salon_transactions
      where owner_id in(select reminder_dot_private.salon_members()) and kind='expense' and status='pending'),0)
    - coalesce((select sum(amount) from public.pretty_salon_expense_payments
      where owner_id in(select reminder_dot_private.salon_members())),0))
$$;

-- Evitar registrar sobre un periodo cerrado o anterior a un cierre (caja acumulada),
-- y evitar competir con un cuadre iniciado o reabierto de ese periodo o posterior.
create or replace function reminder_dot_private.salon_open_date(p_date date) returns void
language plpgsql stable set search_path=pg_catalog as $$
begin
  if p_date is null or not isfinite(p_date) then raise exception 'Fecha obligatoria y válida.' using errcode='22023'; end if;
  if exists(select 1 from public.pretty_salon_settlements
     where accounting_date>=p_date and status in ('finalized','in_progress','reopened')) then
    raise exception 'Fecha afecta un cuadre cerrado o en revisión. Usá el flujo manual de conciliación.' using errcode='PT409';
  end if;
end $$;

create or replace function reminder_dot_private.salon_plan(p_request jsonb) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare
  v_kind text:=p_request->>'kind'; v_keys text[]; v_date date; v_amount numeric;
  v_pending numeric; v_target public.pretty_salon_transactions%rowtype;
  v_result jsonb:=jsonb_build_object('status','ready','request',p_request);
begin
  if jsonb_typeof(p_request) is distinct from 'object' then raise exception 'Movimiento inválido.' using errcode='22023'; end if;
  v_keys:=case v_kind
    when 'income' then array['kind','date','amount','concept','category','method','status','contact','notes']
    when 'expense' then array['kind','date','amount','concept','category','method','status','contact','notes']
    when 'transfer' then array['kind','date','amount','from_method','to_method','notes']
    when 'expense_payment' then array['kind','date','amount','method','notes']
    when 'borrow' then array['kind','date','amount','method','borrower','notes']
    when 'repay' then array['kind','date','amount','method','borrower','notes']
    when 'collect' then array['kind','date','transaction_id','method']
  end;
  if v_keys is null or not (p_request ?& v_keys) or p_request-v_keys<>'{}'::jsonb
     or exists(select 1 from jsonb_each(p_request) a where jsonb_typeof(a.value) is distinct from
        case when a.key='amount' then 'number' else 'string' end) then
    raise exception 'Campos incompletos o no permitidos para el tipo de movimiento.' using errcode='22023';
  end if;
  if p_request->>'date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Usá fecha AAAA-MM-DD.' using errcode='22023'; end if;
  v_date:=(p_request->>'date')::date;
  perform reminder_dot_private.salon_open_date(v_date);
  if coalesce(p_request->>'notes','') ~* 'cuadre[[:space:]]+id:' or length(coalesce(p_request->>'notes',''))>1000 then
    raise exception 'Notas inválidas.' using errcode='22023';
  end if;
  if v_kind<>'collect' then
    v_amount:=(p_request->>'amount')::numeric;
    if not (v_amount>0 and v_amount<=9999999999.99 and v_amount=trunc(v_amount,2)) then raise exception 'Importe positivo exacto en centavos requerido.' using errcode='22023'; end if;
  end if;
  if v_kind in ('income','expense') then
    if length(btrim(p_request->>'concept')) not between 1 and 200 or length(p_request->>'contact')>200
       or p_request->>'status' not in ('paid','pending')
       or (v_kind='income' and (p_request->>'category' not in ('Servicios','Productos','Membresias','Paquetes','Propinas','Otros ingresos')
           or p_request->>'method' not in ('Efectivo','Cuenta Banco','Credito')))
       or (v_kind='expense' and (p_request->>'category' not in ('Insumos','Salarios','Prestamo','Alcaldia','Servicios basicos','Marketing','Limpieza','Equipo','Otros gastos')
           or p_request->>'method' not in ('Efectivo','Cuenta Banco','Tarjeta de credito')))
       or (p_request->>'method' in ('Credito','Tarjeta de credito') and p_request->>'status'<>'pending') then
      raise exception 'Concepto, categoría, medio o estado inválido.' using errcode='22023';
    end if;
  elsif v_kind='transfer' then
    if p_request->>'from_method' not in ('Efectivo','Cuenta Banco') or p_request->>'to_method' not in ('Efectivo','Cuenta Banco')
       or p_request->>'from_method'=p_request->>'to_method' then raise exception 'Medios de traslado inválidos.' using errcode='22023'; end if;
  elsif v_kind='expense_payment' then
    if p_request->>'method' not in ('Efectivo','Cuenta Banco','Donacion') then raise exception 'Medio de abono inválido.' using errcode='22023'; end if;
    v_pending:=reminder_dot_private.salon_pending_expenses();
    if v_amount>v_pending then raise exception 'El abono supera el pendiente vigente.' using errcode='PT409'; end if;
    v_result:=v_result||jsonb_build_object('pending_expenses_before',v_pending,'pending_expenses_after',v_pending-v_amount);
  elsif v_kind in ('borrow','repay') then
    if p_request->>'method' not in ('Efectivo','Cuenta Banco') or length(btrim(p_request->>'borrower')) not between 1 and 200 then
      raise exception 'Responsable y medio válidos requeridos.' using errcode='22023';
    end if;
  elsif v_kind='collect' then
    if p_request->>'method' not in ('Efectivo','Cuenta Banco') or v_date<>(now() at time zone 'America/El_Salvador')::date then
      raise exception 'El cobro usa la fecha actual y un medio de caja válido.' using errcode='22023';
    end if;
    select * into v_target from public.pretty_salon_transactions
    where id=(p_request->>'transaction_id')::uuid and owner_id in(select reminder_dot_private.salon_members())
      and kind='income' and status='pending';
    if not found then raise exception 'Ingreso pendiente no disponible.' using errcode='PT409'; end if;
    perform reminder_dot_private.salon_open_date(v_target.transaction_date);
    v_result:=v_result||jsonb_build_object('target',jsonb_build_object('id',v_target.id,'date',v_target.transaction_date,
       'concept',v_target.concept,'category',v_target.category,'contact',v_target.contact,'amount',v_target.amount,
       'method',v_target.payment_method,'status',v_target.status,'notes',v_target.notes,'updated_at',v_target.updated_at));
  end if;
  return v_result;
end $$;

create or replace function public.pretty_salon_dot_lookup(p_query text default '') returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
  perform reminder_dot_private.salon_owner();
  if length(coalesce(p_query,''))>200 then raise exception 'Búsqueda demasiado larga.' using errcode='22023'; end if;
  return jsonb_build_object('pending_expenses',reminder_dot_private.salon_pending_expenses(),
    'pending_income',coalesce((select jsonb_agg(to_jsonb(t)) from (
      select id,transaction_date,concept,contact,amount,category,payment_method
      from public.pretty_salon_transactions
      where owner_id in(select reminder_dot_private.salon_members()) and kind='income' and status='pending'
        and (strpos(lower(concept),lower(coalesce(p_query,'')))>0 or strpos(lower(contact),lower(coalesce(p_query,'')))>0 or id::text=p_query)
      order by transaction_date desc,id limit 25) t),'[]'::jsonb));
end $$;

create or replace function public.pretty_salon_dot_preview(p_request jsonb) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
  perform reminder_dot_private.salon_owner();
  return reminder_dot_private.salon_plan(p_request);
end $$;

create or replace function public.pretty_salon_dot_register(p_operation_id uuid,p_request jsonb,p_expected_preview jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid; v_previous reminder_dot_private.salon_operations%rowtype;
  v_plan jsonb; v_result jsonb; v_id uuid; v_kind text:=p_request->>'kind';
  v_date date; v_amount numeric; v_notes text;
begin
  v_owner:=reminder_dot_private.salon_owner();
  if p_operation_id is null or p_expected_preview is null then raise exception 'Faltan clave y resumen revisado.' using errcode='22023'; end if;
  -- El flujo manual escribe directamente; este bloqueo se coordina también con sus INSERT/UPDATE/DELETE.
  lock table public.pretty_salon_settlements,public.pretty_salon_transactions,public.pretty_salon_expense_payments,
    public.pretty_salon_cash_transfers,public.pretty_salon_loan_movements in share row exclusive mode;
  lock table public.pretty_salon_team_members in share mode;
  perform 1 from reminder_dot_private.identities where dot_id=auth.uid() for share;
  -- Serializar la revocación del permiso con la escritura.
  perform 1 from reminder_dot_private.salon_permissions where dot_id=auth.uid() and active for share;
  if not found then raise exception 'Permiso revocado.' using errcode='42501'; end if;
  if v_owner is distinct from reminder_dot_private.salon_owner() then raise exception 'Vínculo modificado.' using errcode='42501'; end if;
  select * into v_previous from reminder_dot_private.salon_operations where dot_id=auth.uid() and operation_id=p_operation_id;
  if found then
    if v_previous.owner_id<>v_owner or v_previous.request is distinct from p_request or v_previous.preview is distinct from p_expected_preview then
      raise exception 'Clave de operación reutilizada con otros datos.' using errcode='PT409';
    end if;
    return v_previous.result;
  end if;
  v_plan:=reminder_dot_private.salon_plan(p_request);
  if v_plan is distinct from p_expected_preview then return jsonb_build_object('status','review_required','preview',v_plan); end if;
  v_date:=(p_request->>'date')::date; v_amount:=(p_request->>'amount')::numeric; v_notes:=btrim(coalesce(p_request->>'notes',''));
  if v_kind in ('income','expense') then
    insert into public.pretty_salon_transactions(owner_id,kind,transaction_date,concept,category,amount,payment_method,status,contact,notes)
    values(v_owner,v_kind,v_date,btrim(p_request->>'concept'),p_request->>'category',v_amount,p_request->>'method',p_request->>'status',btrim(p_request->>'contact'),v_notes) returning id into v_id;
  elsif v_kind='transfer' then
    insert into public.pretty_salon_cash_transfers(owner_id,transfer_date,from_method,to_method,amount,notes)
    values(v_owner,v_date,p_request->>'from_method',p_request->>'to_method',v_amount,v_notes) returning id into v_id;
  elsif v_kind='expense_payment' then
    insert into public.pretty_salon_expense_payments(owner_id,payment_date,payment_method,amount,notes)
    values(v_owner,v_date,p_request->>'method',v_amount,v_notes) returning id into v_id;
  elsif v_kind in ('borrow','repay') then
    insert into public.pretty_salon_loan_movements(owner_id,movement_date,movement_type,borrower,payment_method,amount,notes)
    values(v_owner,v_date,v_kind,btrim(p_request->>'borrower'),p_request->>'method',v_amount,v_notes) returning id into v_id;
  elsif v_kind='collect' then
    update public.pretty_salon_transactions set payment_method=p_request->>'method',status='paid',
      notes=concat_ws(E'\n',nullif(btrim(notes),''),'Cobrado el '||to_char(v_date,'DD/MM/YYYY')||' por '||(p_request->>'method')||'.')
    where id=(p_request->>'transaction_id')::uuid and kind='income' and status='pending'
      and owner_id in(select reminder_dot_private.salon_members()) returning id into v_id;
    if not found then raise exception 'Ingreso ya cobrado o modificado.' using errcode='PT409'; end if;
  end if;
  v_result:=jsonb_build_object('status','registered','movement_id',v_id,'operation_id',p_operation_id,'summary',v_plan);
  insert into reminder_dot_private.salon_operations(dot_id,operation_id,owner_id,request,preview,result)
   values(auth.uid(),p_operation_id,v_owner,p_request,v_plan,v_result);
  return v_result;
end $$;

create or replace function public.pretty_salon_dot_result(p_operation_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.salon_owner();
begin
  return (select result from reminder_dot_private.salon_operations where dot_id=auth.uid() and owner_id=v_owner and operation_id=p_operation_id);
end $$;

revoke all on function reminder_dot_private.salon_owner(),reminder_dot_private.salon_members(),reminder_dot_private.salon_pending_expenses(),
  reminder_dot_private.salon_open_date(date),reminder_dot_private.salon_plan(jsonb) from public,anon,authenticated,reminder_dot;
revoke all on function public.pretty_salon_dot_lookup(text),public.pretty_salon_dot_preview(jsonb),public.pretty_salon_dot_register(uuid,jsonb,jsonb),public.pretty_salon_dot_result(uuid)
  from public,anon,authenticated,reminder_dot;
grant execute on function public.pretty_salon_dot_lookup(text),public.pretty_salon_dot_preview(jsonb),public.pretty_salon_dot_register(uuid,jsonb,jsonb),public.pretty_salon_dot_result(uuid) to reminder_dot;
do $$ begin
 if exists(select 1 from pg_class where relnamespace='public'::regnamespace and relkind in ('r','p','v','m','f')
    and (has_table_privilege('reminder_dot',oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
    or has_any_column_privilege('reminder_dot',oid,'SELECT,INSERT,UPDATE,REFERENCES'))) then
   raise exception 'Dot tiene acceso directo inesperado.';
 end if;
 if has_function_privilege('reminder_dot','public.delete_pretty_salon_settlement(uuid)','EXECUTE') then
   raise exception 'Dot tiene acceso a eliminar cuadres.';
 end if;
end $$;
commit;
