-- Aplicar después de recordatorios_crear_aporte.sql. Permisos de transición intactos.

begin;

-- Solo los aportes sin vínculos financieros admiten correcciones tradicionales.
-- El bloqueo de la fila padre también impide nuevas referencias FK mientras se edita.
create or replace function public.reminder_lock_legacy_payment(p_owner_id uuid, p_payment_id uuid)
returns public.reminder_shared_payments
language plpgsql
set search_path = pg_catalog
as $$
declare
  v_payment public.reminder_shared_payments%rowtype;
begin
  select * into v_payment from public.reminder_shared_payments
    where id = p_payment_id and owner_id = p_owner_id for update;
  if not found then
    raise exception 'Aporte inexistente o ajeno.' using errcode = '42501';
  end if;

  if not exists (select 1 from public.reminder_shared_cases
      where id = v_payment.case_id and owner_id = p_owner_id) then
    raise exception 'El caso del aporte requiere conciliación de referencias.' using errcode = '42501';
  end if;
  perform 1 from public.reminder_fund_allocations where payment_id = p_payment_id for update;
  if exists (select 1 from public.reminder_fund_allocations
    where payment_id = p_payment_id and (owner_id <> p_owner_id or case_id <> v_payment.case_id)) then
    raise exception 'Los destinos del aporte requieren conciliación de referencias.' using errcode = '42501';
  end if;
  if v_payment.operation_id is not null or v_payment.receipt_id is not null
    or exists (select 1 from public.reminder_obligation_applications where payment_id = p_payment_id)
    or exists (select 1 from public.reminder_card_applications where payment_id = p_payment_id
      or fund_allocation_id in (select id from public.reminder_fund_allocations where payment_id = p_payment_id))
    or exists (select 1 from public.reminder_fund_allocations where payment_id = p_payment_id and source_type <> 'legacy')
    -- Incluye excedentes reconstruidos que todavía no generaron filas por cuota.
    or exists (select 1 from public.reminder_financial_operations
      where owner_id = p_owner_id and operation_type = 'historical_reconstruction'
        and result @> jsonb_build_array(jsonb_build_object('credits',
          jsonb_build_array(jsonb_build_object('paymentId', p_payment_id))))) then
    raise exception 'El aporte tiene historial financiero protegido. Requiere conciliación.' using errcode = '23503';
  end if;
  return v_payment;
end;
$$;
revoke all on function public.reminder_lock_legacy_payment(uuid, uuid) from public, anon, authenticated;

create or replace function public.reminder_update_payment(
  p_owner_id uuid,
  p_operation_id uuid,
  p_payment_id uuid,
  p_case_id uuid,
  p_participant_id uuid,
  p_amount numeric,
  p_paid_at date,
  p_method text,
  p_route text,
  p_account_id uuid,
  p_card_id uuid,
  p_notes text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_owner_id uuid := auth.uid();
  v_case_type text;
  v_method text := btrim(coalesce(p_method, ''));
  v_notes text := btrim(coalesce(p_notes, ''));
  v_hash text;
  v_existing public.reminder_financial_operations%rowtype;
  v_payment public.reminder_shared_payments%rowtype;
  v_allocation_id uuid;
  v_retained numeric;
  v_result jsonb;
begin
  if v_owner_id is null or p_owner_id is distinct from v_owner_id then
    raise exception 'La sesión no corresponde al propietario del aporte.' using errcode = '42501';
  end if;
  if p_operation_id is null or p_payment_id is null or p_case_id is null or p_participant_id is null
    or p_paid_at is null or not isfinite(p_paid_at) then
    raise exception 'Faltan datos del aporte.' using errcode = '22023';
  end if;
  -- numeric sin escala en la entrada permite rechazar fracciones antes del INSERT.
  if p_amount is null or not (p_amount > 0 and p_amount <= 9999999999.99 and p_amount = trunc(p_amount, 2)) then
    raise exception 'El importe debe ser positivo y exacto en centavos.' using errcode = '22023';
  end if;
  if p_route is null or p_route not in ('account', 'direct_card')
    or (p_route = 'account' and p_card_id is not null)
    or (p_route = 'direct_card' and (p_card_id is null or p_account_id is not null)) then
    raise exception 'La ruta del aporte y su destino son incompatibles.' using errcode = '22023';
  end if;

  v_hash := encode(sha256(convert_to(jsonb_build_object(
    'action', 'update_payment', 'payment_id', p_payment_id, 'case_id', p_case_id, 'participant_id', p_participant_id,
    'amount_cents', (p_amount * 100)::bigint, 'paid_at', p_paid_at, 'method', v_method,
    'route', p_route, 'account_id', p_account_id, 'card_id', p_card_id, 'notes', v_notes
  )::text, 'UTF8')), 'hex');

  perform public.reminder_lock_owner(v_owner_id);
  select * into v_existing from public.reminder_financial_operations
    where owner_id = v_owner_id and id = p_operation_id;
  if found then
    if v_existing.operation_type <> 'legacy_write' or v_existing.request_hash <> v_hash then
      raise exception 'La clave de operación ya corresponde a otros datos.' using errcode = '22023';
    end if;
    return v_existing.result;
  end if;

  v_payment := public.reminder_lock_legacy_payment(v_owner_id, p_payment_id);
  if v_payment.case_id <> p_case_id then
    raise exception 'El aporte no corresponde al caso.' using errcode = '42501';
  end if;
  -- Los bloqueos de fila evitan que se eliminen o cambien las claves referenciadas
  -- mientras se confirma. Se mantienen los excedentes del formulario anterior.
  select case_type into v_case_type from public.reminder_shared_cases
    where id = p_case_id and owner_id = v_owner_id for share;
  if not found then
    raise exception 'Caso inexistente o ajeno.' using errcode = '42501';
  end if;
  perform 1 from public.reminder_case_participants
    where id = p_participant_id and owner_id = v_owner_id and case_id = p_case_id for key share;
  if not found then
    raise exception 'El participante no corresponde al caso.' using errcode = '42501';
  end if;
  -- Compras compartidas históricamente permiten un aporte sin cuenta identificada.
  if p_route = 'account' and v_case_type = 'installment' and p_account_id is null then
    raise exception 'Seleccioná la cuenta receptora.' using errcode = '22023';
  end if;
  if p_account_id is not null then
    perform 1 from public.reminder_savings_accounts
      where id = p_account_id and owner_id = v_owner_id for key share;
    if not found then
      raise exception 'Cuenta inexistente o ajena.' using errcode = '42501';
    end if;
  end if;
  if p_card_id is not null then
    perform 1 from public.reminder_credit_cards
      where id = p_card_id and owner_id = v_owner_id for key share;
    if not found then
      raise exception 'Tarjeta inexistente o ajena.' using errcode = '42501';
    end if;
  end if;

  -- Al coexistir ambas modalidades, un participante con aplicaciones explícitas
  -- requiere el flujo distribuido. El bloqueo común hace atómica esta decisión.
  if exists (select 1 from public.reminder_obligation_applications
    where owner_id = v_owner_id and case_id = p_case_id and participant_id = p_participant_id
      and origin = 'confirmed') then
    raise exception 'El participante tiene aplicaciones financieras confirmadas. Usá la recepción distribuida o conciliación.' using errcode = '23503';
  end if;

  -- Solo se reemplaza el destino automático del pago directo anterior.
  -- Los destinos independientes se conservan incluso cuando cambia la ruta.
  select coalesce(sum(amount), 0) into v_retained
    from public.reminder_fund_allocations where payment_id = p_payment_id
      and not (v_payment.route = 'direct_card' and destination_type = 'card'
        and notes = 'Pago directo a la tarjeta');
  if v_retained + (case when p_route = 'direct_card' then p_amount else 0 end) > p_amount then
    raise exception 'El importe no alcanza para los fondos ya destinados. Corregí primero los destinos independientes.' using errcode = '22023';
  end if;

  update public.reminder_shared_payments set participant_id = p_participant_id,
    amount = p_amount, paid_at = p_paid_at, method = v_method, route = p_route,
    account_id = p_account_id, card_id = p_card_id, notes = v_notes
    where id = p_payment_id and owner_id = v_owner_id;
  if v_payment.route = 'direct_card' then
    delete from public.reminder_fund_allocations where payment_id = p_payment_id
      and destination_type = 'card' and notes = 'Pago directo a la tarjeta';
  end if;
  if p_route = 'direct_card' then
    insert into public.reminder_fund_allocations
      (owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, account_id, notes)
    values (v_owner_id, p_case_id, p_payment_id, p_amount, p_paid_at, 'card', p_card_id, null, 'Pago directo a la tarjeta')
    returning id into v_allocation_id;
  end if;
  v_result := jsonb_build_object('payment_id', p_payment_id, 'allocation_id', v_allocation_id);
  insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash, result)
    values (v_owner_id, p_operation_id, 'legacy_write', v_hash, v_result);
  return v_result;
end;
$$;

create or replace function public.reminder_delete_payment(
  p_owner_id uuid, p_operation_id uuid, p_payment_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_owner_id uuid := auth.uid();
  v_hash text;
  v_existing public.reminder_financial_operations%rowtype;
  v_result jsonb;
begin
  if v_owner_id is null or p_owner_id is distinct from v_owner_id then
    raise exception 'La sesión no corresponde al propietario del aporte.' using errcode = '42501';
  end if;
  if p_operation_id is null or p_payment_id is null then
    raise exception 'Faltan datos del aporte.' using errcode = '22023';
  end if;
  v_hash := encode(sha256(convert_to(jsonb_build_object(
    'action', 'delete_payment', 'payment_id', p_payment_id)::text, 'UTF8')), 'hex');
  perform public.reminder_lock_owner(v_owner_id);
  select * into v_existing from public.reminder_financial_operations
    where owner_id = v_owner_id and id = p_operation_id;
  if found then
    if v_existing.operation_type <> 'legacy_write' or v_existing.request_hash <> v_hash then
      raise exception 'La clave de operación ya corresponde a otros datos.' using errcode = '22023';
    end if;
    return v_existing.result;
  end if;
  perform public.reminder_lock_legacy_payment(v_owner_id, p_payment_id);
  delete from public.reminder_shared_payments where id = p_payment_id and owner_id = v_owner_id;
  v_result := jsonb_build_object('payment_id', p_payment_id, 'deleted', true);
  insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash, result)
    values (v_owner_id, p_operation_id, 'legacy_write', v_hash, v_result);
  return v_result;
end;
$$;

revoke all on function public.reminder_update_payment(uuid, uuid, uuid, uuid, uuid, numeric, date, text, text, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.reminder_update_payment(uuid, uuid, uuid, uuid, uuid, numeric, date, text, text, uuid, uuid, text) to authenticated;
revoke all on function public.reminder_delete_payment(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.reminder_delete_payment(uuid, uuid, uuid) to authenticated;

commit;
