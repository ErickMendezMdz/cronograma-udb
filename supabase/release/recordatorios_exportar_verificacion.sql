\set ON_ERROR_STOP on
begin isolation level repeatable read read only;
\ir recordatorios_snapshot_source.sql
select jsonb_build_object(
 'snapshot', :'snapshot'::jsonb,
 'applications',(select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]') from public.reminder_obligation_applications a),
 'cardApplications',(select coalesce(jsonb_agg(to_jsonb(a) order by id),'[]') from public.reminder_card_applications a),
 'operations',(select coalesce(jsonb_agg(to_jsonb(o) order by owner_id,id),'[]') from public.reminder_financial_operations o where operation_type='historical_reconstruction')
);
commit;
