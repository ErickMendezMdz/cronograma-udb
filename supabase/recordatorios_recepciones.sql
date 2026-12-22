-- Aplicar después de recordatorios_destinos_fondos.sql.
-- RPC sin interfaz: recepción y asignación inicial. Todas las cifras del plan están en centavos.
begin;

-- Normalización compartida; los destinos no permiten elegir un número de cuota.
create or replace function public.reminder_receipt_request(
  p_owner_id uuid, p_account_id uuid, p_payer_name text, p_amount numeric,
  p_received_at date, p_notes text, p_targets jsonb
) returns jsonb language plpgsql stable set search_path = pg_catalog as $$
declare
  v_targets jsonb;
  v_total numeric;
begin
  if auth.uid() is null or p_owner_id is distinct from auth.uid() then
    raise exception 'La sesión no corresponde al propietario de la recepción.' using errcode = '42501';
  end if;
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

-- Lee una fotografía coherente. La confirmación llama nuevamente a esta función
-- después de adquirir el bloqueo del propietario y los bloqueos de las filas.
create or replace function public.reminder_receipt_plan(p_request jsonb)
returns jsonb language plpgsql stable set search_path = pg_catalog as $$
declare
  v_owner uuid := (p_request->>'owner_id')::uuid;
  v_target record;
  v_purchase record;
  v_share bigint;
  v_count integer;
  v_remaining bigint;
  v_applied bigint := 0;
  v_piece bigint;
  v_due bigint;
  v_paid numeric;
  v_advance record;
  v_recovery bigint;
  v_recovery_left bigint;
  v_recoveries jsonb;
  v_total_recovered bigint := 0;
  v_quota integer;
  v_rows jsonb := '[]'::jsonb;
  v_status text := 'ready';
  v_issues jsonb := '[]'::jsonb;
begin
  if p_request->>'account_id' is not null and not exists (select 1 from public.reminder_savings_accounts
    where id = (p_request->>'account_id')::uuid and owner_id = v_owner) then
    raise exception 'Cuenta receptora inexistente o ajena.' using errcode = '42501';
  end if;
  for v_target in select * from jsonb_to_recordset(p_request->'targets')
    t(case_id uuid, purchase_id uuid, participant_id uuid, amount_cents bigint)
  loop
    select c.case_type, p.amount, p.purchase_date, p.first_installment_date, p.installment_count,
      p.card_id, s.amount as share_amount into v_purchase
      from public.reminder_shared_cases c
      join public.reminder_shared_purchases p on p.owner_id = c.owner_id and p.case_id = c.id
      join public.reminder_case_participants u on u.owner_id = c.owner_id and u.case_id = c.id
      join public.reminder_purchase_shares s on s.owner_id = c.owner_id and s.purchase_id = p.id and s.participant_id = u.id
      where c.owner_id = v_owner and c.id = v_target.case_id
        and p.id = v_target.purchase_id and u.id = v_target.participant_id;
    if not found then
      raise exception 'La compra, el caso y el participante deben corresponder al propietario y a una responsabilidad registrada.' using errcode = '42501';
    end if;
    if v_purchase.card_id is not null and not exists (select 1 from public.reminder_credit_cards
      where id = v_purchase.card_id and owner_id = v_owner) then
      raise exception 'La tarjeta de la compra no corresponde al propietario.' using errcode = '42501';
    end if;
    v_share := (v_purchase.share_amount * 100)::bigint;
    v_count := v_purchase.installment_count;
    if v_purchase.case_type = 'shared' then
      v_count := 1;
      -- El portal compartido deriva la parte usando todos los participantes actuales.
      if v_share <> (select ceil(v_purchase.amount * 100 / count(*)) from public.reminder_case_participants
        where owner_id = v_owner and case_id = v_target.case_id) then
        v_status := 'reconciliation_required';
        v_issues := v_issues || jsonb_build_array(jsonb_build_object('reason', 'shared_share_mismatch', 'target', to_jsonb(v_target)));
        continue;
      end if;
    end if;

    -- Una fuente heredada aún no atribuida o con crédito excedente puede cubrir
    -- obligaciones futuras. Exigir conciliación evita consumir ese dinero dos veces
    -- o inventar el orden de compras coincidentes.
    if exists (
      select 1 from public.reminder_shared_payments p
      where p.owner_id = v_owner and p.case_id = v_target.case_id and p.participant_id = v_target.participant_id
        and p.operation_id is null
        and p.amount <> (select coalesce(sum(a.amount), 0) from public.reminder_obligation_applications a
          where a.owner_id = v_owner and a.payment_id = p.id and a.origin = 'historical_reconstructed' and a.reversed_at is null)
    ) or exists (
      select 1 from public.reminder_fund_allocations f
      join public.reminder_shared_payments p on p.id = f.payment_id
      where f.owner_id = v_owner and p.owner_id = v_owner and p.case_id = v_target.case_id
        and p.participant_id = v_target.participant_id and f.source_type = 'legacy' and f.destination_type = 'card'
        and f.amount <> (select coalesce(sum(a.amount), 0) from public.reminder_card_applications a
          where a.owner_id = v_owner and a.fund_allocation_id = f.id and a.origin = 'historical_reconstructed')
    ) or exists (
      select 1 from public.reminder_obligation_applications a
      where a.owner_id = v_owner and a.case_id = v_target.case_id and a.purchase_id = v_target.purchase_id
        and a.participant_id = v_target.participant_id and a.reversed_at is null and a.installment_number > v_count
    ) then
      v_status := 'reconciliation_required';
      v_issues := v_issues || jsonb_build_array(jsonb_build_object('reason', 'legacy_or_schedule_requires_reconciliation', 'target', to_jsonb(v_target)));
      continue;
    end if;

    v_remaining := v_target.amount_cents;
    for v_quota in 1..v_count loop
      v_due := v_share / v_count + case when v_quota <= v_share % v_count then 1 else 0 end;
      select coalesce(sum(amount) * 100, 0) into v_paid from public.reminder_obligation_applications
        where owner_id = v_owner and case_id = v_target.case_id and purchase_id = v_target.purchase_id
          and participant_id = v_target.participant_id and installment_number = v_quota and reversed_at is null;
      if v_paid > v_due then
        v_status := 'reconciliation_required';
        v_issues := v_issues || jsonb_build_array(jsonb_build_object('reason', 'coverage_exceeds_obligation', 'target', to_jsonb(v_target), 'installment_number', v_quota));
        exit;
      end if;
      v_piece := least(v_remaining, v_due - v_paid);
      if v_piece = 0 then continue; end if;
      -- Recuperar primero adelantos de esta obligación, en orden de registro.
      v_recovery_left := v_piece;
      v_recoveries := '[]'::jsonb;
      for v_advance in select a.id, (a.amount * 100)::bigint -
        coalesce((select sum(f.amount * 100)::bigint from public.reminder_fund_allocations f
          where f.owner_id = v_owner and f.advance_card_application_id = a.id and f.reversed_at is null), 0) as remaining
        from public.reminder_card_applications a
        where a.owner_id = v_owner and a.case_id = v_target.case_id and a.purchase_id = v_target.purchase_id
          and a.participant_id = v_target.participant_id and a.installment_number = v_quota and a.source_type = 'owner_advance'
        order by a.created_at, a.id
      loop
        v_recovery := least(v_recovery_left, greatest(0, v_advance.remaining));
        if v_recovery = 0 then continue; end if;
        v_recoveries := v_recoveries || jsonb_build_array(jsonb_build_object('advance_id', v_advance.id, 'amount_cents', v_recovery));
        v_total_recovered := v_total_recovered + v_recovery;
        v_recovery_left := v_recovery_left - v_recovery;
      end loop;
      v_rows := v_rows || jsonb_build_array(jsonb_build_object(
        'case_id', v_target.case_id, 'purchase_id', v_target.purchase_id, 'participant_id', v_target.participant_id,
        'installment_number', v_quota, 'card_id', v_purchase.card_id,
        'due_date', case when v_purchase.case_type = 'shared' then v_purchase.purchase_date
          else (v_purchase.first_installment_date + make_interval(months => v_quota - 1))::date end,
        'assigned_cents', v_due, 'covered_before_cents', v_paid::bigint,
        'amount_cents', v_piece, 'recoveries', v_recoveries, 'pending_after_cents', (v_due - v_paid - v_piece)::bigint));
      v_remaining := v_remaining - v_piece;
      v_applied := v_applied + v_piece;
    end loop;
  end loop;

  if v_status <> 'ready' then
    -- No presentar una parte como confirmable cuando otra requiere una operación futura.
    v_rows := '[]'::jsonb;
    v_applied := 0;
    v_total_recovered := 0;
  end if;
  return jsonb_build_object('status', v_status, 'request', p_request, 'applications', v_rows,
    'applied_cents', v_applied, 'recovered_cents', v_total_recovered, 'remaining_cents', (p_request->>'amount_cents')::bigint - v_applied,
    'issues', v_issues);
end;
$$;

create or replace function public.reminder_preview_receipt(
  p_owner_id uuid, p_account_id uuid, p_payer_name text, p_amount numeric,
  p_received_at date, p_notes text, p_targets jsonb
) returns jsonb language sql stable security definer set search_path = pg_catalog as $$
  select public.reminder_receipt_plan(public.reminder_receipt_request(
    p_owner_id, p_account_id, p_payer_name, p_amount, p_received_at, p_notes, p_targets));
$$;

-- Compartido por la confirmación inicial y las distribuciones posteriores.
-- Se invoca después de adquirir el bloqueo de propietario.
create or replace function public.reminder_lock_receipt_targets(p_owner_id uuid, p_account_id uuid, p_request jsonb)
returns void language plpgsql set search_path = pg_catalog as $$
begin
  -- Protege las filas que alimentan el cálculo durante la confirmación,
  -- incluidas las referencias que todavía se editan por el flujo anterior.
  perform 1 from public.reminder_savings_accounts where owner_id = p_owner_id and id = p_account_id for key share;
  perform 1 from public.reminder_shared_cases where owner_id = p_owner_id
    and id in (select (t->>'case_id')::uuid from jsonb_array_elements(p_request->'targets') t) order by id for update;
  perform 1 from public.reminder_case_participants where owner_id = p_owner_id
    and case_id in (select (t->>'case_id')::uuid from jsonb_array_elements(p_request->'targets') t) order by id for update;
  perform 1 from public.reminder_shared_purchases where owner_id = p_owner_id
    and case_id in (select (t->>'case_id')::uuid from jsonb_array_elements(p_request->'targets') t) order by id for update;
  perform 1 from public.reminder_purchase_shares where owner_id = p_owner_id
    and purchase_id in (select (t->>'purchase_id')::uuid from jsonb_array_elements(p_request->'targets') t) order by id for share;
  perform 1 from public.reminder_shared_payments where owner_id = p_owner_id
    and case_id in (select (t->>'case_id')::uuid from jsonb_array_elements(p_request->'targets') t) order by id for update;
  perform 1 from public.reminder_fund_allocations where owner_id = p_owner_id
    and case_id in (select (t->>'case_id')::uuid from jsonb_array_elements(p_request->'targets') t) order by id for share;

end;
$$;

-- Un aporte por caso y participante en cada operación, vinculado a la recepción original.
create or replace function public.reminder_apply_receipt_plan(
  p_owner_id uuid, p_operation_id uuid, p_receipt_id uuid, p_plan jsonb
) returns void language plpgsql set search_path = pg_catalog as $$
declare
  v_receipt public.reminder_payment_receipts%rowtype;
  v_payment_id uuid;
  v_group record;
  v_row record;
  v_application_id uuid;
  v_recovery record;
begin
  select * into strict v_receipt from public.reminder_payment_receipts
    where owner_id = p_owner_id and id = p_receipt_id;
  -- Un aporte por caso y participante. Las aplicaciones identifican compra y cuota;
  -- el depositante queda exclusivamente en la recepción y no en el responsable.
  for v_group in select case_id, participant_id, sum(amount_cents) as cents
    from jsonb_to_recordset(p_plan->'applications') t(case_id uuid, participant_id uuid, amount_cents bigint)
    group by case_id, participant_id order by case_id, participant_id
  loop
    insert into public.reminder_shared_payments
      (owner_id, case_id, participant_id, amount, paid_at, method, route, account_id, notes, receipt_id, operation_id)
      values (p_owner_id, v_group.case_id, v_group.participant_id, v_group.cents / 100.0, v_receipt.received_at,
        'Transferencia', 'account', v_receipt.account_id, v_receipt.notes, p_receipt_id, p_operation_id)
      returning id into v_payment_id;
    for v_row in select * from jsonb_to_recordset(p_plan->'applications')
      t(case_id uuid, purchase_id uuid, participant_id uuid, installment_number integer, amount_cents bigint, recoveries jsonb)
      where case_id = v_group.case_id and participant_id = v_group.participant_id
    loop
      insert into public.reminder_obligation_applications
        (owner_id, case_id, payment_id, purchase_id, participant_id, installment_number, amount, operation_id, origin)
        values (p_owner_id, v_row.case_id, v_payment_id, v_row.purchase_id, v_row.participant_id,
          v_row.installment_number, v_row.amount_cents / 100.0, p_operation_id, 'confirmed')
        returning id into v_application_id;
      for v_recovery in select * from jsonb_to_recordset(v_row.recoveries) t(advance_id uuid, amount_cents bigint)
      loop
        insert into public.reminder_fund_allocations(owner_id, case_id, payment_id, amount, allocated_at,
          destination_type, source_type, operation_id, purchase_id, participant_id, installment_number,
          obligation_application_id, advance_card_application_id, notes)
        values(p_owner_id, v_row.case_id, v_payment_id, v_recovery.amount_cents / 100.0, v_receipt.received_at,
          'recovery', 'payment', p_operation_id, v_row.purchase_id, v_row.participant_id, v_row.installment_number,
          v_application_id, v_recovery.advance_id, 'Recuperación de adelanto propio');
      end loop;
    end loop;
  end loop;
end;
$$;

revoke all on function public.reminder_lock_receipt_targets(uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function public.reminder_apply_receipt_plan(uuid, uuid, uuid, jsonb) from public, anon, authenticated;

create or replace function public.reminder_confirm_receipt(
  p_owner_id uuid, p_operation_id uuid, p_account_id uuid, p_payer_name text, p_amount numeric,
  p_received_at date, p_notes text, p_targets jsonb, p_expected_preview jsonb
) returns jsonb language plpgsql security definer set search_path = pg_catalog as $$
declare
  v_request jsonb;
  v_plan jsonb;
  v_hash text;
  v_existing public.reminder_financial_operations%rowtype;
  v_receipt_id uuid;
  v_result jsonb;
begin
  v_request := public.reminder_receipt_request(p_owner_id, p_account_id, p_payer_name, p_amount,
    p_received_at, p_notes, p_targets);
  if p_operation_id is null or p_expected_preview is null then
    raise exception 'Falta la clave de operación o la propuesta revisada.' using errcode = '22023';
  end if;
  v_hash := encode(sha256(convert_to(jsonb_build_object(
    'action', 'confirm_receipt', 'request', v_request, 'preview', p_expected_preview)::text, 'UTF8')), 'hex');
  perform public.reminder_lock_owner(p_owner_id);
  select * into v_existing from public.reminder_financial_operations
    where owner_id = p_owner_id and id = p_operation_id;
  if found then
    if v_existing.operation_type <> 'receipt' or v_existing.request_hash <> v_hash then
      raise exception 'La clave de operación ya corresponde a otros datos.' using errcode = '22023';
    end if;
    return v_existing.result;
  end if;

  perform public.reminder_lock_receipt_targets(p_owner_id, p_account_id, v_request);

  v_plan := public.reminder_receipt_plan(v_request);
  if v_plan->>'status' <> 'ready' then
    return jsonb_build_object('status', v_plan->>'status', 'preview', v_plan);
  end if;
  if v_plan is distinct from p_expected_preview then
    return jsonb_build_object('status', 'review_required', 'preview', v_plan);
  end if;

  insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash)
    values (p_owner_id, p_operation_id, 'receipt', v_hash);
  insert into public.reminder_payment_receipts
    (owner_id, operation_id, payer_name, account_id, amount, received_at, notes)
    values (p_owner_id, p_operation_id, v_request->>'payer_name', p_account_id, p_amount, p_received_at, v_request->>'notes')
    returning id into v_receipt_id;

  perform public.reminder_apply_receipt_plan(p_owner_id, p_operation_id, v_receipt_id, v_plan);
  v_result := jsonb_build_object('status', 'confirmed', 'receipt_id', v_receipt_id, 'preview', v_plan);
  update public.reminder_financial_operations set result = v_result where owner_id = p_owner_id and id = p_operation_id;
  return v_result;
end;
$$;

revoke all on function public.reminder_receipt_request(uuid, uuid, text, numeric, date, text, jsonb) from public, anon, authenticated;
revoke all on function public.reminder_receipt_plan(jsonb) from public, anon, authenticated;
revoke all on function public.reminder_preview_receipt(uuid, uuid, text, numeric, date, text, jsonb) from public, anon, authenticated;
grant execute on function public.reminder_preview_receipt(uuid, uuid, text, numeric, date, text, jsonb) to authenticated;
revoke all on function public.reminder_confirm_receipt(uuid, uuid, uuid, text, numeric, date, text, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.reminder_confirm_receipt(uuid, uuid, uuid, text, numeric, date, text, jsonb, jsonb) to authenticated;

commit;
