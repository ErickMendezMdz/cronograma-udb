-- Incremental sobre recordatorios_dot_directos_multiple.sql.
-- La operación real conserva el ajuste firmado en result.preview.request.rounding.
-- El calendario original y las filas financieras históricas se conservan.
begin;

create or replace function reminder_dot_private.rounding_effects(p_owner uuid)
returns table(case_id uuid,purchase_id uuid,participant_id uuid,installment_number integer,delta_cents bigint)
language sql stable security invoker set search_path=pg_catalog as $$
  select r.case_id,r.purchase_id,r.participant_id,e.quota,sum(e.delta)::bigint
  from public.reminder_financial_operations o
  cross join lateral jsonb_to_recordset(o.result#>'{preview,request,rounding}')
    r(case_id uuid,purchase_id uuid,participant_id uuid,source_quota integer,last_quota integer,delta_cents integer)
  cross join lateral (values (r.source_quota,r.delta_cents),(r.last_quota,-r.delta_cents)) e(quota,delta)
  where o.owner_id=p_owner and o.operation_type='card_payment' and o.result->>'status'='confirmed'
  group by r.case_id,r.purchase_id,r.participant_id,e.quota
$$;
revoke all on function reminder_dot_private.rounding_effects(uuid) from public,anon,authenticated,reminder_dot;
grant execute on function reminder_dot_private.rounding_effects(uuid) to authenticated;

create or replace function reminder_dot_private.financial_snapshot(p_owner_id uuid)
returns jsonb language sql stable security invoker set search_path=pg_catalog as $$
 select jsonb_build_object(
 'coverage',coalesce((select jsonb_agg(to_jsonb(t)) from (
   select case_id,purchase_id,participant_id,installment_number,
     sum(received_cents) received_cents,sum(historical_received_cents) historical_received_cents,
     sum(card_cents) card_cents,sum(historical_card_cents) historical_card_cents,sum(delta_cents) rounding_cents
   from (
     select case_id,purchase_id,participant_id,installment_number,sum(amount*100) received_cents,
       coalesce(sum(amount*100) filter(where origin='historical_reconstructed'),0) historical_received_cents,0 card_cents,0 historical_card_cents,0 delta_cents
       from public.reminder_obligation_applications where owner_id=p_owner_id and reversed_at is null group by 1,2,3,4
     union all
     select case_id,purchase_id,participant_id,installment_number,0,0,sum(amount*100),
       coalesce(sum(amount*100) filter(where origin='historical_reconstructed'),0),0
       from public.reminder_card_applications where owner_id=p_owner_id group by 1,2,3,4
     union all
     select case_id,purchase_id,participant_id,installment_number,0,0,0,0,delta_cents
       from reminder_dot_private.rounding_effects(p_owner_id)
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

create or replace function public.reminder_obligation_amount(p_owner uuid,p_case uuid,p_purchase uuid,p_person uuid,p_number integer)
returns numeric language plpgsql stable set search_path=pg_catalog as $$
declare v record; v_cents bigint; v_count integer;
begin
  select c.case_type,p.amount,p.installment_count,s.amount share_amount into v
    from public.reminder_shared_cases c join public.reminder_shared_purchases p on p.case_id=c.id and p.owner_id=c.owner_id
    join public.reminder_case_participants u on u.case_id=c.id and u.owner_id=c.owner_id
    join public.reminder_purchase_shares s on s.purchase_id=p.id and s.participant_id=u.id and s.owner_id=c.owner_id
    where c.owner_id=p_owner and c.id=p_case and p.id=p_purchase and u.id=p_person;
  if not found then raise exception 'Obligación inexistente o ajena.' using errcode='42501'; end if;
  v_cents := (v.share_amount*100)::bigint;
  v_count := case when v.case_type='shared' then 1 else v.installment_count end;
  if v.case_type='shared' and v_cents <> (select ceil(v.amount*100/count(*)) from public.reminder_case_participants where owner_id=p_owner and case_id=p_case) then
    raise exception 'Responsabilidad compartida requiere conciliación.' using errcode='23503';
  end if;
  if p_number is null or p_number<1 or p_number>v_count then raise exception 'Cuota inválida.' using errcode='22023'; end if;
  return (coalesce((select delta_cents from reminder_dot_private.rounding_effects(p_owner)
    where case_id=p_case and purchase_id=p_purchase and participant_id=p_person and installment_number=p_number),0)
    +v_cents/v_count + case when p_number<=v_cents%v_count then 1 else 0 end)/100.0;
end $$;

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
  v_deltas jsonb;
  v_adjustment jsonb;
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

    -- Los efectos aprobados se consultan una vez por obligación.
    select jsonb_object_agg(installment_number,delta_cents) into v_deltas
      from reminder_dot_private.rounding_effects(v_owner)
      where case_id=v_target.case_id and purchase_id=v_target.purchase_id and participant_id=v_target.participant_id;
    select x into v_adjustment from jsonb_array_elements(p_request->'rounding') x
      where (x->>'purchase_id')::uuid=v_target.purchase_id and (x->>'participant_id')::uuid=v_target.participant_id;
    v_remaining := v_target.amount_cents;
    for v_quota in 1..v_count loop
      v_due := v_share / v_count + case when v_quota <= v_share % v_count then 1 else 0 end;
      v_due := v_due + coalesce((v_deltas->>v_quota::text)::bigint,0)
        + case when v_quota=(v_adjustment->>'source_quota')::integer then (v_adjustment->>'delta_cents')::integer
               when v_quota=(v_adjustment->>'last_quota')::integer then -(v_adjustment->>'delta_cents')::integer
               else 0 end;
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

-- El importe marcado debe corresponder a una sola cuota sin pagos previos.
-- La última cuota todavía pendiente se busca en la misma compra y responsabilidad.
create or replace function reminder_dot_private.rounding_adjustment(
  p_owner uuid,p_target jsonb,p_source integer
) returns jsonb language plpgsql stable set search_path=pg_catalog as $$
declare
  v_case uuid:=(p_target->>'case_id')::uuid;
  v_purchase uuid:=(p_target->>'purchase_id')::uuid;
  v_person uuid:=(p_target->>'participant_id')::uuid;
  v_real bigint:=(p_target->>'amount_cents')::bigint;
  v_count integer;
  v_first record;
  v_last record;
  v_quota record;
  v_delta integer;
begin
  select b.installment_count into v_count
    from public.reminder_shared_purchases b
    join public.reminder_shared_cases c on c.id=b.case_id and c.owner_id=b.owner_id
    where c.owner_id=p_owner and c.id=v_case and c.case_type='installment' and c.status='active'
      and b.id=v_purchase and b.card_id is not null;
  if not found or p_source is null or p_source<1 or p_source>=v_count then return null; end if;
  for v_quota in
    select q.n, q.due, coalesce(a.paid,0) paid, coalesce(t.covered,0) covered
    from (select n,public.reminder_obligation_amount(p_owner,v_case,v_purchase,v_person,n)*100 due
          from generate_series(1,v_count) n) q
    left join (select installment_number,sum(amount)*100 paid from public.reminder_obligation_applications
      where owner_id=p_owner and case_id=v_case and purchase_id=v_purchase and participant_id=v_person
        and reversed_at is null group by installment_number) a on a.installment_number=q.n
    left join (select installment_number,sum(amount)*100 covered from public.reminder_card_applications
      where owner_id=p_owner and case_id=v_case and purchase_id=v_purchase and participant_id=v_person
      group by installment_number) t on t.installment_number=q.n
    where q.due>coalesce(a.paid,0) order by q.n
  loop
    if v_first is null then v_first:=v_quota; end if;
    v_last:=v_quota;
  end loop;
  if v_first is null or v_first.n<>p_source or v_first.paid<>0 or v_first.covered<>0
    or v_last.n<=p_source or abs(v_real-v_first.due)<>1 then return null; end if;
  v_delta:=v_real-v_first.due;
  if v_last.due-v_delta<=v_last.paid or v_last.due-v_delta<v_last.covered then return null; end if;
  return jsonb_build_object('case_id',v_case,'purchase_id',v_purchase,'participant_id',v_person,
    'source_quota',p_source,'last_quota',v_last.n,'delta_cents',v_delta,
    'scheduled_cents',v_first.due,'actual_cents',v_real,'last_before_cents',v_last.due,
    'last_after_cents',v_last.due-v_delta,'last_paid_cents',v_last.paid,'last_card_cents',v_last.covered);
end $$;

create or replace function reminder_dot_private.direct_request(p reminder_dot_private.direct_proposals)
returns jsonb language sql stable set search_path=pg_catalog as $$
  select jsonb_build_object('owner_id',p.owner_id,'account_id',null,'amount_cents',(p.amount*100)::bigint,
    'targets',reminder_dot_private.direct_targets(p))
    || case when p.preview?'rounding' then jsonb_build_object('rounding',p.preview->'rounding') else '{}'::jsonb end
$$;

create or replace function reminder_dot_private.direct_financial_plan(p_request jsonb,p_card_id uuid)
returns jsonb language plpgsql stable set search_path=pg_catalog as $$
declare
  v_plan jsonb;
  v_adjustment jsonb;
  v_target jsonb;
  v_issue text;
begin
  -- Volver a comprobar el ajuste exacto bajo el bloqueo del propietario.
  for v_adjustment in select * from jsonb_array_elements(p_request->'rounding') loop
    select x into v_target from jsonb_array_elements(p_request->'targets') x
      where x->>'purchase_id'=v_adjustment->>'purchase_id';
    if v_target is null or reminder_dot_private.rounding_adjustment((p_request->>'owner_id')::uuid,
      v_target,(v_adjustment->>'source_quota')::integer) is distinct from v_adjustment then
      return jsonb_build_object('status','review_required','applications','[]'::jsonb,
        'issue','El ajuste de redondeo requiere revisión. Verificá el saldo y la última cuota pendiente.');
    end if;
  end loop;
  v_plan:=public.reminder_receipt_plan(p_request);
  if v_plan->>'status'<>'ready' then
    v_issue:='La obligación requiere conciliación.';
  elsif (v_plan->>'remaining_cents')::bigint<>0 then
    v_issue:='El monto supera el saldo pendiente de una compra.';
  elsif (v_plan->>'recovered_cents')::bigint<>0 then
    v_issue:='Hay adelantos propios pendientes de recuperar.';
  elsif exists (
    select 1 from jsonb_to_recordset(v_plan->'applications') a(case_id uuid,purchase_id uuid,participant_id uuid,
      card_id uuid,installment_number integer,assigned_cents bigint,amount_cents bigint)
    where a.card_id is distinct from p_card_id or a.amount_cents+(
      select coalesce(sum(x.amount*100),0) from public.reminder_card_applications x
      where x.owner_id=(p_request->>'owner_id')::uuid and x.case_id=a.case_id and x.purchase_id=a.purchase_id
        and x.participant_id=a.participant_id and x.installment_number=a.installment_number)>a.assigned_cents
  ) then
    v_issue:='La tarjeta o su saldo no coincide con el pago directo.';
  end if;
  return v_plan||jsonb_build_object('issue',v_issue);
end $$;

create or replace function reminder_dot_private.direct_plan(p reminder_dot_private.direct_proposals)
returns jsonb language plpgsql stable set search_path=pg_catalog as $$
declare
  v_targets jsonb:=reminder_dot_private.direct_targets(p);
  v_labels jsonb;
  v_plan jsonb;
  v_duplicates jsonb;
begin
  select jsonb_agg(jsonb_build_object('title',c.title,'description',b.description,'participant',u.name,
    'card',t.name,'purchase_id',b.id,'amount_cents',a.amount_cents) order by b.id)
    into v_labels
    from jsonb_to_recordset(v_targets) a(case_id uuid,purchase_id uuid,participant_id uuid,amount_cents bigint)
    join public.reminder_shared_cases c on c.owner_id=p.owner_id and c.id=a.case_id and c.status='active'
    join public.reminder_shared_purchases b on b.owner_id=c.owner_id and b.case_id=c.id and b.id=a.purchase_id
    join public.reminder_case_participants u on u.owner_id=c.owner_id and u.case_id=c.id and u.id=a.participant_id
    join public.reminder_purchase_shares s on s.owner_id=c.owner_id and s.purchase_id=b.id and s.participant_id=u.id
    join public.reminder_credit_cards t on t.owner_id=c.owner_id and t.id=b.card_id and t.id=p.card_id;
  if coalesce(jsonb_array_length(v_labels),0)<>jsonb_array_length(v_targets) then
    return jsonb_build_object('issue','Una compra, tarjeta o responsable no está disponible.',
      'applications','[]'::jsonb,'duplicates','[]'::jsonb);
  end if;
  v_plan:=reminder_dot_private.direct_financial_plan(reminder_dot_private.direct_request(p),p.card_id);
  select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'date',m.paid_at,'amount',m.amount,
    'route',m.route,'same_reference',lower(btrim(m.notes))=p.reference) order by m.id),'[]'::jsonb)
    into v_duplicates
    from public.reminder_shared_payments m
    where m.owner_id=p.owner_id and (m.route='direct_card' and m.card_id=p.card_id or exists (
      select 1 from public.reminder_fund_allocations f where f.owner_id=m.owner_id
        and f.payment_id=m.id and f.destination_type='card' and f.card_id=p.card_id))
      and (lower(btrim(m.notes))=p.reference or (m.paid_at=p.paid_at and exists (
        select 1 from jsonb_to_recordset(v_targets) a(case_id uuid,participant_id uuid,amount_cents bigint)
        where a.case_id=m.case_id and a.participant_id=m.participant_id
        group by a.case_id,a.participant_id
        having m.amount*100=sum(a.amount_cents) or bool_or(m.amount*100=a.amount_cents))));
  -- Las propuestas de una compra conservan el formato anterior, incluidas las pendientes.
  if p.targets is null then
    v_labels:=(v_labels->0)-array['purchase_id','amount_cents'];
  else
    v_labels:=jsonb_build_object('purchases',v_labels,'card',v_labels->0->'card');
  end if;
  if p.preview?'rounding' then v_labels:=v_labels||jsonb_build_object('rounding',p.preview->'rounding'); end if;
  return v_labels||jsonb_build_object('applications',v_plan->'applications','issue',v_plan->'issue','duplicates',v_duplicates);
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
    v_result:=reminder_dot_private.apply_direct(v_owner,v_row.id,v_row.card_id,v_row.paid_at,v_row.reference,
      reminder_dot_private.direct_request(v_row));
    if v_result->>'status' is distinct from 'confirmed'
      or v_result->'preview'->'applications' is distinct from v_plan->'applications' then
      raise exception 'El reparto cambió durante la confirmación.' using errcode='PT409';
    end if;
  end if;
  update reminder_dot_private.direct_proposals set status=p_decision,decided_by=v_owner,decided_at=now(),
    payment_id=(v_result->>'payment_id')::uuid where id=v_row.id returning * into v_row;
  return reminder_dot_private.direct_view(v_row);
end $$;

-- La revisión actualiza exclusivamente la propuesta existente. La aprobación
-- posterior vuelve a comprobar el reparto y conserva la misma clave financiera.
create or replace function public.reminder_dot_review_rounding(
  p_proposal_id uuid,p_revision integer,p_expected_preview jsonb,p_purchase_id uuid,p_source integer
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
  v_owner uuid:=reminder_dot_private.reviewer();
  v_row reminder_dot_private.direct_proposals%rowtype;
  v_target jsonb;
  v_adjustments jsonb;
  v_adjustment jsonb;
begin
  perform public.reminder_lock_owner(v_owner);
  select * into v_row from reminder_dot_private.direct_proposals
    where owner_id=v_owner and id=p_proposal_id for update;
  if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
  if v_row.status<>'pending' or v_row.revision is distinct from p_revision
    or v_row.preview is distinct from p_expected_preview then
    raise exception 'La revisión cambió. Volvé a consultar la propuesta.' using errcode='PT409';
  end if;
  select x into v_target from jsonb_array_elements(reminder_dot_private.direct_targets(v_row)) x
    where (x->>'purchase_id')::uuid=p_purchase_id;
  if not found then raise exception 'La compra no pertenece a esta propuesta.' using errcode='22023'; end if;
  select coalesce(jsonb_agg(x order by x->>'purchase_id'),'[]'::jsonb) into v_adjustments
    from jsonb_array_elements(v_row.preview->'rounding') x where (x->>'purchase_id')::uuid<>p_purchase_id;
  if p_source is not null then
    v_adjustment:=reminder_dot_private.rounding_adjustment(v_owner,v_target,p_source);
    if v_adjustment is null then
      raise exception 'Requiere revisión. Solo se permite un centavo en una cuota sin pagos previos y con otra cuota pendiente.' using errcode='PT409';
    end if;
    v_adjustments:=v_adjustments||jsonb_build_array(v_adjustment);
  end if;
  v_row.preview:=v_row.preview-'rounding';
  if jsonb_array_length(v_adjustments)>0 then
    v_row.preview:=v_row.preview||jsonb_build_object('rounding',v_adjustments);
  end if;
  v_row.preview:=reminder_dot_private.direct_plan(v_row);
  if v_row.preview->>'issue' is not null and p_source is not null then
    raise exception '%',v_row.preview->>'issue' using errcode='PT409';
  end if;
  update reminder_dot_private.direct_proposals set preview=v_row.preview,revision=revision+1
    where id=v_row.id returning * into v_row;
  return reminder_dot_private.direct_view(v_row)||'{"status":"review_required"}'::jsonb;
end $$;

-- El flujo manual exige un ajuste explícito y la misma confirmación de importes.
create or replace function public.reminder_direct_rounding_payment(
  p_owner_id uuid,p_operation_id uuid,p_case_id uuid,p_purchase_id uuid,p_participant_id uuid,
  p_card_id uuid,p_amount numeric,p_paid_at date,p_notes text,p_expected_rounding jsonb
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
begin
  if auth.uid() is null or p_owner_id is distinct from auth.uid() or
    exists(select 1 from reminder_dot_private.identities where dot_id=auth.uid()) then
    raise exception 'Solo el propietario puede confirmar un ajuste.' using errcode='42501';
  end if;
  if p_operation_id is null or p_card_id is null or p_case_id is null or p_purchase_id is null or p_participant_id is null
    or p_paid_at is null or not isfinite(p_paid_at) or p_amount is null or not(p_amount>0 and p_amount<=9999999999.99 and p_amount=trunc(p_amount,2))
    or jsonb_typeof(p_expected_rounding) is distinct from 'object' then
    raise exception 'Datos de redondeo inválidos.' using errcode='22023';
  end if;
  return reminder_dot_private.apply_direct(p_owner_id,p_operation_id,p_card_id,p_paid_at,p_notes,
    jsonb_build_object('owner_id',p_owner_id,'account_id',null,'amount_cents',(p_amount*100)::bigint,
      'targets',jsonb_build_array(jsonb_build_object('case_id',p_case_id,'purchase_id',p_purchase_id,
        'participant_id',p_participant_id,'amount_cents',(p_amount*100)::bigint)),
      'rounding',jsonb_build_array(p_expected_rounding)));
end $$;

revoke all on function reminder_dot_private.rounding_adjustment(uuid,jsonb,integer),
  reminder_dot_private.direct_request(reminder_dot_private.direct_proposals),
  public.reminder_dot_review_rounding(uuid,integer,jsonb,uuid,integer),
  public.reminder_direct_rounding_payment(uuid,uuid,uuid,uuid,uuid,uuid,numeric,date,text,jsonb)
  from public,anon,authenticated,reminder_dot;
grant execute on function public.reminder_dot_review_rounding(uuid,integer,jsonb,uuid,integer),
  public.reminder_direct_rounding_payment(uuid,uuid,uuid,uuid,uuid,uuid,numeric,date,text,jsonb) to authenticated;
commit;
