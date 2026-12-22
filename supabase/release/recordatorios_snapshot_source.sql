-- Lectura reutilizada por la exportación y por la comprobación previa a persistir.
-- En psql, el resultado único queda en la variable snapshot (no se imprime).
with source as (
 select jsonb_build_object(
 'reminder_credit_cards',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reminder_credit_cards t),
 'reminder_savings_accounts',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reminder_savings_accounts t),
 'reminder_shared_cases',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reminder_shared_cases t),
 'reminder_case_participants',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reminder_case_participants t),
 'reminder_shared_purchases',(select coalesce(jsonb_agg(to_jsonb(t) order by purchase_date desc,id),'[]') from public.reminder_shared_purchases t),
 'reminder_purchase_shares',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reminder_purchase_shares t),
 'reminder_shared_payments',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reminder_shared_payments t),
 'reminder_fund_allocations',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.reminder_fund_allocations t),
 'newFinancialCounts',jsonb_build_object(
  'receipts',(select count(*) from public.reminder_payment_receipts),
  'applications',(select count(*) from public.reminder_obligation_applications),
  'cardApplications',(select count(*) from public.reminder_card_applications),
  'operations',(select count(*) from public.reminder_financial_operations where operation_type <> 'legacy_write'),
  'legacyOperations',(select count(*) from public.reminder_financial_operations where operation_type = 'legacy_write'))
 ) as payload
)
select jsonb_build_object('sourceHash',encode(sha256(convert_to(payload::text,'UTF8')),'hex'),'data',payload) as snapshot from source
\gset
