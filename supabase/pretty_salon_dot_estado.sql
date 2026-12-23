-- Migración incremental: aplicar después de pretty_salon_dot.sql.
-- Conserva las operaciones confirmadas y el flujo manual.
begin;

create or replace function reminder_dot_private.salon_movement_snapshot(p_kind text,p_id uuid) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_row jsonb;
begin
  if p_kind in ('income','expense','collect') then
    select jsonb_build_object('owner_id',owner_id,'kind',kind,'date',transaction_date,
      'concept',concept,'category',category,'amount',amount,'method',payment_method,'status',status,'contact',contact,'notes',notes)
      into v_row from public.pretty_salon_transactions where id=p_id;
  elsif p_kind='transfer' then
    select jsonb_build_object('owner_id',owner_id,'kind','transfer','date',transfer_date,
      'from_method',from_method,'to_method',to_method,'amount',amount,'notes',notes)
      into v_row from public.pretty_salon_cash_transfers where id=p_id;
  elsif p_kind='expense_payment' then
    select jsonb_build_object('owner_id',owner_id,'kind','expense_payment','date',payment_date,
      'method',payment_method,'amount',amount,'notes',notes)
      into v_row from public.pretty_salon_expense_payments where id=p_id;
  elsif p_kind in ('borrow','repay') then
    select jsonb_build_object('owner_id',owner_id,'kind',movement_type,'date',movement_date,
      'borrower',borrower,'method',payment_method,'amount',amount,'notes',notes)
      into v_row from public.pretty_salon_loan_movements where id=p_id;
  end if;
  return v_row;
end $$;

-- Reconstruir solamente la instantánea esperada de operaciones anteriores a esta migración.
-- El contrato anterior conservó la solicitud y, para cobros, los datos del ingreso antes del cambio.
create or replace function reminder_dot_private.salon_expected_movement(p_operation reminder_dot_private.salon_operations) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_request jsonb:=p_operation.request; v_target jsonb:=p_operation.preview->'target'; v_expected jsonb;
begin
  if p_operation.result ? 'movement_snapshot' then
    return p_operation.result->'movement_snapshot';
  end if;
  if v_request->>'kind'='collect' then
    -- Las operaciones antiguas de cobro no guardaron el propietario del ingreso.
    return jsonb_build_object('kind','income','date',v_target->'date','concept',v_target->'concept',
      'category',v_target->'category','amount',v_target->'amount','method',v_request->'method',
      'status','paid','contact',v_target->'contact',
      'notes',concat_ws(E'\n',nullif(btrim(v_target->>'notes'),''),'Cobrado el '||
       to_char((v_request->>'date')::date,'DD/MM/YYYY')||' por '||(v_request->>'method')||'.'));
  end if;
  v_expected:=v_request||jsonb_build_object('owner_id',p_operation.owner_id,'notes',btrim(coalesce(v_request->>'notes','')));
  if v_request->>'kind' in ('income','expense') then
    v_expected:=v_expected||jsonb_build_object('concept',btrim(v_request->>'concept'),'contact',btrim(v_request->>'contact'));
  elsif v_request->>'kind' in ('borrow','repay') then
    v_expected:=v_expected||jsonb_build_object('borrower',btrim(v_request->>'borrower'));
  end if;
  return v_expected;
end $$;

create or replace function reminder_dot_private.salon_operation_state(p_operation reminder_dot_private.salon_operations) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_current jsonb; v_expected jsonb; v_status text; v_reason text;
begin
  v_current:=reminder_dot_private.salon_movement_snapshot(p_operation.request->>'kind',(p_operation.result->>'movement_id')::uuid);
  v_expected:=reminder_dot_private.salon_expected_movement(p_operation);
  if v_current is null then
    v_status:='deleted';
  elsif not exists(select 1 from reminder_dot_private.salon_members() m where m=(v_current->>'owner_id')::uuid) then
    v_status:='modified'; v_reason:='scope_changed'; v_current:=null;
  elsif (case when v_expected ? 'owner_id' then v_current else v_current-'owner_id' end) is distinct from v_expected then
    v_status:='modified';
  else
    v_status:='registered';
  end if;
  return (p_operation.result-'movement_snapshot')||jsonb_build_object('status',v_status,
    'current_movement',v_current-'owner_id','state_reason',v_reason);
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
    return reminder_dot_private.salon_operation_state(v_previous);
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
  v_result:=jsonb_build_object('status','registered','movement_id',v_id,'operation_id',p_operation_id,'summary',v_plan,
    'movement_snapshot',reminder_dot_private.salon_movement_snapshot(v_kind,v_id));
  insert into reminder_dot_private.salon_operations(dot_id,operation_id,owner_id,request,preview,result)
   values(auth.uid(),p_operation_id,v_owner,p_request,v_plan,v_result) returning * into v_previous;
  return reminder_dot_private.salon_operation_state(v_previous);
end $$;

create or replace function public.pretty_salon_dot_result(p_operation_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.salon_owner();
begin
  return (select reminder_dot_private.salon_operation_state(o) from reminder_dot_private.salon_operations o
    where dot_id=auth.uid() and owner_id=v_owner and operation_id=p_operation_id);
end $$;

revoke all on function reminder_dot_private.salon_movement_snapshot(text,uuid),
 reminder_dot_private.salon_expected_movement(reminder_dot_private.salon_operations),
 reminder_dot_private.salon_operation_state(reminder_dot_private.salon_operations)
 from public,anon,authenticated,reminder_dot;
revoke all on function public.pretty_salon_dot_register(uuid,jsonb,jsonb),public.pretty_salon_dot_result(uuid)
 from public,anon,authenticated,reminder_dot;
grant execute on function public.pretty_salon_dot_register(uuid,jsonb,jsonb),public.pretty_salon_dot_result(uuid) to reminder_dot;
commit;
