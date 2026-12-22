-- Aplicar después de recordatorios_editar_eliminar_aporte.sql.
-- Las tres RPC usan el mismo bloqueo de propietario y registro idempotente de los aportes.
begin;

create or replace function public.reminder_manage_legacy_allocation(
  p_action text, p_owner_id uuid, p_operation_id uuid, p_allocation_id uuid,
  p_case_id uuid, p_payment_id uuid, p_amount numeric, p_allocated_at date,
  p_destination_type text, p_card_id uuid, p_account_id uuid, p_notes text
)
returns jsonb
language plpgsql
set search_path = pg_catalog
as $$
declare
  v_owner_id uuid := auth.uid();
  v_hash text;
  v_existing public.reminder_financial_operations%rowtype;
  v_payment public.reminder_shared_payments%rowtype;
  v_allocation public.reminder_fund_allocations%rowtype;
  v_payment_id uuid;
  v_allocation_id uuid := p_allocation_id;
  v_case_type text;
  v_notes text := btrim(coalesce(p_notes, ''));
  v_used numeric;
  v_result jsonb;
begin
  if v_owner_id is null or p_owner_id is distinct from v_owner_id then
    raise exception 'La sesión no corresponde al propietario del destino.' using errcode = '42501';
  end if;
  if p_operation_id is null or p_action is null or p_action not in ('create', 'update', 'delete')
    or (p_action <> 'create' and p_allocation_id is null) then
    raise exception 'Faltan datos del destino.' using errcode = '22023';
  end if;
  if p_action <> 'delete' then
    if p_case_id is null or p_payment_id is null or p_allocated_at is null or not isfinite(p_allocated_at) then
      raise exception 'Faltan datos del destino.' using errcode = '22023';
    end if;
    if p_amount is null or not (p_amount > 0 and p_amount <= 9999999999.99 and p_amount = trunc(p_amount, 2)) then
      raise exception 'El importe debe ser positivo y exacto en centavos.' using errcode = '22023';
    end if;
    if p_destination_type is null or p_destination_type not in ('card', 'savings', 'other')
      or (p_destination_type = 'card' and (p_card_id is null or p_account_id is not null))
      or (p_destination_type = 'savings' and (p_account_id is null or p_card_id is not null))
      or (p_destination_type = 'other' and (p_card_id is not null or p_account_id is not null)) then
      raise exception 'El tipo y las referencias del destino son incompatibles.' using errcode = '22023';
    end if;
    if v_notes = 'Pago directo a la tarjeta' then
      raise exception 'La nota del pago directo está reservada para el aporte que lo genera.' using errcode = '22023';
    end if;
  end if;
  v_hash := encode(sha256(convert_to(jsonb_build_object(
    'action', p_action || '_allocation', 'allocation_id', p_allocation_id,
    'case_id', p_case_id, 'payment_id', p_payment_id, 'amount_cents', (p_amount * 100)::bigint,
    'allocated_at', p_allocated_at, 'destination_type', p_destination_type,
    'card_id', p_card_id, 'account_id', p_account_id, 'notes', v_notes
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

  if p_action = 'create' then
    v_payment_id := p_payment_id;
  else
    select * into v_allocation from public.reminder_fund_allocations
      where id = p_allocation_id and owner_id = v_owner_id;
    if not found then
      raise exception 'Destino inexistente o ajeno.' using errcode = '42501';
    end if;
    if v_allocation.source_type <> 'legacy' or v_allocation.payment_id is null then
      raise exception 'El destino tiene historial financiero protegido. Requiere conciliación.' using errcode = '23503';
    end if;
    v_payment_id := v_allocation.payment_id;
  end if;

  -- Bloquea el aporte y sus destinos, y comprueba aplicaciones y fuentes históricas.
  v_payment := public.reminder_lock_legacy_payment(v_owner_id, v_payment_id);
  if p_action <> 'create' then
    -- Volver a leer bajo los bloqueos de fila adquiridos por el helper.
    select * into v_allocation from public.reminder_fund_allocations
      where id = p_allocation_id and owner_id = v_owner_id and payment_id = v_payment_id;
    if not found then
      raise exception 'El destino cambió. Actualizá los datos y confirmá nuevamente.' using errcode = '42501';
    end if;
    if v_payment.route = 'direct_card' and v_allocation.destination_type = 'card'
      and v_allocation.notes = 'Pago directo a la tarjeta' then
      raise exception 'Corregí el pago directo desde el aporte que lo generó.' using errcode = '22023';
    end if;
  end if;

  if p_action = 'delete' then
    delete from public.reminder_fund_allocations where id = p_allocation_id and owner_id = v_owner_id;
    v_result := jsonb_build_object('allocation_id', p_allocation_id, 'payment_id', v_payment_id, 'deleted', true);
  else
    if v_payment.case_id <> p_case_id or v_payment_id <> p_payment_id then
      raise exception 'El destino debe conservar el aporte y caso de origen.' using errcode = '42501';
    end if;
    select case_type into v_case_type from public.reminder_shared_cases
      where id = p_case_id and owner_id = v_owner_id for share;
    if not found then
      raise exception 'Caso inexistente o ajeno.' using errcode = '42501';
    end if;
    perform 1 from public.reminder_case_participants
      where id = v_payment.participant_id and owner_id = v_owner_id and case_id = p_case_id for key share;
    if not found then
      raise exception 'El participante del aporte requiere conciliación.' using errcode = '42501';
    end if;
    if v_case_type = 'installment' and p_destination_type <> 'card' then
      raise exception 'En tasa cero el destino independiente debe ser una tarjeta.' using errcode = '22023';
    end if;
    if p_action = 'create' and v_payment.route = 'direct_card' then
      raise exception 'Corregí el pago directo desde el aporte que lo generó.' using errcode = '22023';
    end if;
    if p_card_id is not null then
      perform 1 from public.reminder_credit_cards where id = p_card_id and owner_id = v_owner_id for key share;
      if not found then
        raise exception 'Tarjeta inexistente o ajena.' using errcode = '42501';
      end if;
    end if;
    if p_account_id is not null then
      perform 1 from public.reminder_savings_accounts where id = p_account_id and owner_id = v_owner_id for key share;
      if not found then
        raise exception 'Cuenta inexistente o ajena.' using errcode = '42501';
      end if;
    end if;

    -- En edición se sustituye la fila existente: su importe se excluye una vez.
    select coalesce(sum(amount), 0) into v_used from public.reminder_fund_allocations
      where payment_id = v_payment_id and id is distinct from p_allocation_id;
    if v_used + p_amount > v_payment.amount then
      raise exception 'El monto supera el saldo disponible del aporte (%).', greatest(0, v_payment.amount - v_used)
        using errcode = '22023';
    end if;
    if p_action = 'create' then
      insert into public.reminder_fund_allocations
        (owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, account_id, notes)
      values (v_owner_id, p_case_id, v_payment_id, p_amount, p_allocated_at, p_destination_type, p_card_id, p_account_id, v_notes)
      returning id into v_allocation_id;
    else
      update public.reminder_fund_allocations set amount = p_amount, allocated_at = p_allocated_at,
        destination_type = p_destination_type, card_id = p_card_id, account_id = p_account_id, notes = v_notes
        where id = p_allocation_id and owner_id = v_owner_id;
    end if;
    v_result := jsonb_build_object('allocation_id', v_allocation_id, 'payment_id', v_payment_id);
  end if;

  insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash, result)
    values (v_owner_id, p_operation_id, 'legacy_write', v_hash, v_result);
  return v_result;
end;
$$;
revoke all on function public.reminder_manage_legacy_allocation(text, uuid, uuid, uuid, uuid, uuid, numeric, date, text, uuid, uuid, text) from public, anon, authenticated;

create or replace function public.reminder_create_allocation(
  p_owner_id uuid, p_operation_id uuid, p_case_id uuid, p_payment_id uuid,
  p_amount numeric, p_allocated_at date, p_destination_type text, p_card_id uuid, p_account_id uuid, p_notes text
)
returns jsonb language sql security definer set search_path = pg_catalog
as $$
  select public.reminder_manage_legacy_allocation('create', p_owner_id, p_operation_id, null,
    p_case_id, p_payment_id, p_amount, p_allocated_at, p_destination_type, p_card_id, p_account_id, p_notes);
$$;

create or replace function public.reminder_update_allocation(
  p_owner_id uuid, p_operation_id uuid, p_allocation_id uuid, p_case_id uuid, p_payment_id uuid,
  p_amount numeric, p_allocated_at date, p_destination_type text, p_card_id uuid, p_account_id uuid, p_notes text
)
returns jsonb language sql security definer set search_path = pg_catalog
as $$
  select public.reminder_manage_legacy_allocation('update', p_owner_id, p_operation_id, p_allocation_id,
    p_case_id, p_payment_id, p_amount, p_allocated_at, p_destination_type, p_card_id, p_account_id, p_notes);
$$;

create or replace function public.reminder_delete_allocation(p_owner_id uuid, p_operation_id uuid, p_allocation_id uuid)
returns jsonb language sql security definer set search_path = pg_catalog
as $$
  select public.reminder_manage_legacy_allocation('delete', p_owner_id, p_operation_id, p_allocation_id,
    null, null, null, null, null, null, null, null);
$$;

revoke all on function public.reminder_create_allocation(uuid, uuid, uuid, uuid, numeric, date, text, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.reminder_create_allocation(uuid, uuid, uuid, uuid, numeric, date, text, uuid, uuid, text) to authenticated;
revoke all on function public.reminder_update_allocation(uuid, uuid, uuid, uuid, uuid, numeric, date, text, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.reminder_update_allocation(uuid, uuid, uuid, uuid, uuid, numeric, date, text, uuid, uuid, text) to authenticated;
revoke all on function public.reminder_delete_allocation(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.reminder_delete_allocation(uuid, uuid, uuid) to authenticated;

commit;
