-- Aplicar después de recordatorios_compras.sql y recordatorios_aportes_distribuidos.sql.
-- Transición: creación transaccional del aporte tradicional; los movimientos conservan
-- su formato heredado para permitir edición, eliminación y destinos desde el formulario actual.

begin;

-- Punto común de serialización para las futuras operaciones financieras del módulo.
-- El bloqueo es transaccional, por propietario, y se libera al confirmar o revertir.
create or replace function public.reminder_lock_owner(p_owner_id uuid)
returns void
language sql
set search_path = pg_catalog
as $$
  select pg_advisory_xact_lock(hashtextextended('recordatorios:' || p_owner_id::text, 0));
$$;
revoke all on function public.reminder_lock_owner(uuid) from public, anon, authenticated;

create or replace function public.reminder_create_payment(
  p_owner_id uuid,
  p_operation_id uuid,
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
  v_payment_id uuid;
  v_allocation_id uuid;
  v_result jsonb;
begin
  if v_owner_id is null or p_owner_id is distinct from v_owner_id then
    raise exception 'La sesión no corresponde al propietario del aporte.' using errcode = '42501';
  end if;
  if p_operation_id is null or p_case_id is null or p_participant_id is null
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
    'action', 'create_payment', 'case_id', p_case_id, 'participant_id', p_participant_id,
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

  -- Los bloqueos de fila evitan que se eliminen o cambien las claves referenciadas
  -- mientras se confirma. La creación admite los excedentes del formulario anterior.
  select case_type into v_case_type from public.reminder_shared_cases
    where id = p_case_id and owner_id = v_owner_id for key share;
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

  insert into public.reminder_shared_payments
    (owner_id, case_id, participant_id, amount, paid_at, method, route, account_id, card_id, notes)
  values (v_owner_id, p_case_id, p_participant_id, p_amount, p_paid_at, v_method, p_route, p_account_id, p_card_id, v_notes)
  returning id into v_payment_id;

  if p_route = 'direct_card' then
    insert into public.reminder_fund_allocations
      (owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, account_id, notes)
    values (v_owner_id, p_case_id, v_payment_id, p_amount, p_paid_at, 'card', p_card_id, null, 'Pago directo a la tarjeta')
    returning id into v_allocation_id;
  end if;

  -- El registro idempotente conserva el resultado original, incluso si el movimiento
  -- posteriormente se edita/elimina mediante el flujo heredado. No reconstruye cuotas.
  v_result := jsonb_build_object('payment_id', v_payment_id, 'allocation_id', v_allocation_id);
  insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash, result)
    values (v_owner_id, p_operation_id, 'legacy_write', v_hash, v_result);
  return v_result;
end;
$$;

revoke all on function public.reminder_create_payment(uuid, uuid, uuid, uuid, numeric, date, text, text, uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.reminder_create_payment(uuid, uuid, uuid, uuid, numeric, date, text, text, uuid, uuid, text)
  to authenticated;

commit;
