-- Aplicar después de recordatorios_recepciones.sql (incluye sus helpers compartidos).
-- Distribución posterior: se conserva la recepción original y se asigna su remanente.
begin;

create or replace function public.reminder_distribution_request(
  p_owner_id uuid, p_receipt_id uuid, p_targets jsonb
) returns jsonb language plpgsql stable set search_path = pg_catalog as $$
declare
  v_receipt public.reminder_payment_receipts%rowtype;
begin
  if auth.uid() is null or p_owner_id is distinct from auth.uid() then
    raise exception 'La sesión no corresponde al propietario de la recepción.' using errcode = '42501';
  end if;
  select * into v_receipt from public.reminder_payment_receipts
    where owner_id = p_owner_id and id = p_receipt_id;
  if not found then
    raise exception 'Recepción inexistente o ajena.' using errcode = '42501';
  end if;
  -- El presupuesto de normalización es el total original, inmutable. Así una
  -- reducción concurrente del remanente puede devolver una propuesta actualizada.
  return public.reminder_receipt_request(p_owner_id, v_receipt.account_id, v_receipt.payer_name,
    v_receipt.amount, v_receipt.received_at, v_receipt.notes, p_targets)
    || jsonb_build_object('receipt_id', p_receipt_id);
end;
$$;

create or replace function public.reminder_distribution_plan(p_request jsonb)
returns jsonb language plpgsql stable set search_path = pg_catalog as $$
declare
  v_owner uuid := (p_request->>'owner_id')::uuid;
  v_receipt uuid := (p_request->>'receipt_id')::uuid;
  v_total bigint := (p_request->>'amount_cents')::bigint;
  v_distributed numeric;
  v_available numeric;
  v_requested numeric;
  v_plan jsonb;
  v_status text;
  v_issues jsonb;
begin
  -- Solo las aplicaciones vigentes consumen el remanente. Los destinos a TC son
  -- movimientos de esos mismos fondos, no una segunda distribución.
  select coalesce(sum(a.amount) * 100, 0) into v_distributed
    from public.reminder_shared_payments p
    join public.reminder_obligation_applications a on a.owner_id = p.owner_id and a.payment_id = p.id
    where p.owner_id = v_owner and p.receipt_id = v_receipt and a.reversed_at is null;
  v_available := greatest(0, v_total - v_distributed);
  select coalesce(sum(amount_cents), 0) into v_requested
    from jsonb_to_recordset(p_request->'targets') t(amount_cents bigint);

  -- Se reutiliza la validación de referencias, cobertura histórica, adelantos
  -- pendientes y orden de cuotas. Se ajusta el presupuesto al remanente real.
  v_plan := public.reminder_receipt_plan(p_request);
  v_status := v_plan->>'status';
  v_issues := v_plan->'issues';

  -- Cada aporte vinculado debe estar explicado por sus aplicaciones originales,
  -- incluidas las revertidas. Una vinculación incompleta exige conciliación.
  if v_distributed > v_total or exists (
    select 1 from public.reminder_shared_payments p
      where p.owner_id = v_owner and p.receipt_id = v_receipt
        and p.amount <> (select coalesce(sum(a.amount), 0) from public.reminder_obligation_applications a
          where a.owner_id = p.owner_id and a.payment_id = p.id)
  ) then
    v_status := 'reconciliation_required';
    v_issues := v_issues || jsonb_build_array(jsonb_build_object('reason', 'receipt_coverage_requires_reconciliation'));
  elsif v_status = 'ready' and v_requested > v_available then
    v_status := 'insufficient_remaining';
    v_issues := v_issues || jsonb_build_array(jsonb_build_object('reason', 'requested_exceeds_remaining',
      'requested_cents', v_requested::bigint, 'available_cents', v_available::bigint));
  elsif v_status = 'ready' and (v_plan->>'applied_cents')::bigint = 0 then
    v_status := 'nothing_to_distribute';
  end if;

  if v_status <> 'ready' then
    v_plan := v_plan || jsonb_build_object('applications', '[]'::jsonb, 'applied_cents', 0, 'recovered_cents', 0);
  end if;
  return v_plan || jsonb_build_object('status', v_status, 'issues', v_issues,
    'receipt_id', v_receipt, 'received_cents', v_total, 'distributed_before_cents', v_distributed::bigint,
    'available_cents', v_available::bigint, 'remaining_cents', (v_available - (v_plan->>'applied_cents')::bigint)::bigint);
end;
$$;

create or replace function public.reminder_preview_distribution(
  p_owner_id uuid, p_receipt_id uuid, p_targets jsonb
) returns jsonb language sql stable security definer set search_path = pg_catalog as $$
  select public.reminder_distribution_plan(public.reminder_distribution_request(p_owner_id, p_receipt_id, p_targets));
$$;

create or replace function public.reminder_confirm_distribution(
  p_owner_id uuid, p_operation_id uuid, p_receipt_id uuid, p_targets jsonb, p_expected_preview jsonb
) returns jsonb language plpgsql security definer set search_path = pg_catalog as $$
declare
  v_request jsonb;
  v_plan jsonb;
  v_hash text;
  v_existing public.reminder_financial_operations%rowtype;
  v_result jsonb;
begin
  if auth.uid() is null or p_owner_id is distinct from auth.uid() then
    raise exception 'La sesión no corresponde al propietario de la recepción.' using errcode = '42501';
  end if;
  if p_operation_id is null or p_expected_preview is null then
    raise exception 'Falta la clave de operación o la propuesta revisada.' using errcode = '22023';
  end if;
  perform public.reminder_lock_owner(p_owner_id);
  v_request := public.reminder_distribution_request(p_owner_id, p_receipt_id, p_targets);
  v_hash := encode(sha256(convert_to(jsonb_build_object(
    'action', 'confirm_distribution', 'request', v_request, 'preview', p_expected_preview)::text, 'UTF8')), 'hex');
  select * into v_existing from public.reminder_financial_operations
    where owner_id = p_owner_id and id = p_operation_id;
  if found then
    if v_existing.operation_type <> 'distribution' or v_existing.request_hash <> v_hash then
      raise exception 'La clave de operación ya corresponde a otros datos.' using errcode = '22023';
    end if;
    return v_existing.result;
  end if;

  -- El bloqueo común serializa las distribuciones, también si tienen destinos
  -- diferentes. La fila de recepción y las referencias permanecen fijas al confirmar.
  perform 1 from public.reminder_payment_receipts where owner_id = p_owner_id and id = p_receipt_id for update;
  perform public.reminder_lock_receipt_targets(p_owner_id, (v_request->>'account_id')::uuid, v_request);
  v_plan := public.reminder_distribution_plan(v_request);

  if v_plan->>'status' in ('reconciliation_required', 'recovery_required') then
    return jsonb_build_object('status', v_plan->>'status', 'preview', v_plan);
  end if;
  if v_plan is distinct from p_expected_preview then
    return jsonb_build_object('status', 'review_required', 'preview', v_plan);
  end if;
  if v_plan->>'status' <> 'ready' then
    return jsonb_build_object('status', v_plan->>'status', 'preview', v_plan);
  end if;

  insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash)
    values (p_owner_id, p_operation_id, 'distribution', v_hash);
  perform public.reminder_apply_receipt_plan(p_owner_id, p_operation_id, p_receipt_id, v_plan);
  v_result := jsonb_build_object('status', 'confirmed', 'receipt_id', p_receipt_id, 'preview', v_plan);
  update public.reminder_financial_operations set result = v_result where owner_id = p_owner_id and id = p_operation_id;
  return v_result;
end;
$$;

revoke all on function public.reminder_distribution_request(uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function public.reminder_distribution_plan(jsonb) from public, anon, authenticated;
revoke all on function public.reminder_preview_distribution(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.reminder_preview_distribution(uuid, uuid, jsonb) to authenticated;
revoke all on function public.reminder_confirm_distribution(uuid, uuid, uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.reminder_confirm_distribution(uuid, uuid, uuid, jsonb, jsonb) to authenticated;

commit;
