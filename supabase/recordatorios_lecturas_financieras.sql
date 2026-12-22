begin;
-- Resumen por obligación y participante, sin cargar filas del historial financiero.
create or replace function public.reminder_financial_snapshot(p_owner_id uuid)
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
 where p_owner_id=auth.uid()
$$;
create or replace function public.reminder_list_receipts(p_owner_id uuid,p_offset integer default 0)
returns jsonb language sql stable security invoker set search_path=pg_catalog as $$
 select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc,t.id),'[]'::jsonb) from (
  select r.id,r.payer_name,r.account_id,r.received_at,r.created_at,r.amount,
   coalesce((select sum(a.amount) from public.reminder_shared_payments p join public.reminder_obligation_applications a on a.payment_id=p.id and a.owner_id=p.owner_id
    where p.owner_id=r.owner_id and p.receipt_id=r.id and a.reversed_at is null),0) assigned,
   coalesce((select sum(f.amount) from public.reminder_shared_payments p join public.reminder_fund_allocations f on f.payment_id=p.id and f.owner_id=p.owner_id
    where p.owner_id=r.owner_id and p.receipt_id=r.id and f.destination_type='recovery' and f.reversed_at is null),0) recovered,
   coalesce((select sum(f.amount) from public.reminder_shared_payments p join public.reminder_fund_allocations f on f.payment_id=p.id and f.owner_id=p.owner_id
    where p.owner_id=r.owner_id and p.receipt_id=r.id and f.destination_type='card'),0) card_paid
  from public.reminder_payment_receipts r where r.owner_id=p_owner_id and r.owner_id=auth.uid()
  order by r.created_at desc,r.id offset greatest(0,p_offset) limit 20
 ) t
$$;
create or replace function public.reminder_receipt_history(p_owner_id uuid,p_receipt_id uuid,p_offset integer default 0)
returns jsonb language sql stable security invoker set search_path=pg_catalog as $$
 select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc,t.id),'[]'::jsonb) from (
 select a.id,a.case_id,a.purchase_id,a.participant_id,a.installment_number,a.amount,a.created_at,a.reversed_at,a.operation_id,
  (select notes from public.reminder_financial_operations o where o.owner_id=a.owner_id and o.id=a.reversal_operation_id) reversal_reason,
  coalesce((select sum(f.amount) from public.reminder_fund_allocations f where f.owner_id=a.owner_id and f.obligation_application_id=a.id and f.destination_type='recovery' and f.reversed_at is null),0) recovered,
  coalesce((select sum(f.amount) from public.reminder_fund_allocations f where f.owner_id=a.owner_id and f.obligation_application_id=a.id and f.destination_type='card'),0) card_paid
 from public.reminder_obligation_applications a join public.reminder_shared_payments p on p.id=a.payment_id and p.owner_id=a.owner_id
 where a.owner_id=p_owner_id and a.owner_id=auth.uid() and p.receipt_id=p_receipt_id
 order by a.created_at desc,a.id offset greatest(0,p_offset) limit 20
 ) t
$$;
revoke all on function public.reminder_financial_snapshot(uuid) from public,anon,authenticated;
grant execute on function public.reminder_financial_snapshot(uuid) to authenticated;
revoke all on function public.reminder_list_receipts(uuid,integer) from public,anon,authenticated;
grant execute on function public.reminder_list_receipts(uuid,integer) to authenticated;
revoke all on function public.reminder_receipt_history(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.reminder_receipt_history(uuid,uuid,integer) to authenticated;
create or replace function public.reminder_card_history(p_owner_id uuid,p_offset integer default 0)
returns jsonb language sql stable security invoker set search_path=pg_catalog as $$
 select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc,t.id),'[]'::jsonb) from (
 select f.id,f.case_id,f.purchase_id,f.participant_id,f.installment_number,f.amount,f.source_type,f.allocated_at,f.created_at
 from public.reminder_fund_allocations f where f.owner_id=p_owner_id and f.owner_id=auth.uid() and f.destination_type='card' and f.source_type<>'legacy'
 order by f.created_at desc,f.id offset greatest(0,p_offset) limit 20
 ) t
$$;
revoke all on function public.reminder_card_history(uuid,integer) from public,anon,authenticated;
grant execute on function public.reminder_card_history(uuid,integer) to authenticated;
commit;
