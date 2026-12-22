\set ON_ERROR_STOP on
do $$ begin
 if current_database()<>'recordatorios_validation' or current_user<>'fixture_admin' or inet_server_addr() is not null or current_setting('listen_addresses')<>'' or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then raise exception 'Base descartable requerida'; end if;
end $$;
\ir ../recordatorios_abonos_reversiones.sql
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
-- Se aprovechan los casos ficticios del bloque anterior: cuotas de 50, 100 y adelanto previo.
select public.reminder_pay_card(fixture.id(1),fixture.id(3001),fixture.id(2904),fixture.id(2924),fixture.id(2914),1,null,30,'2020-03-20','Adelanto ficticio');
reset role;
create function fixture.fail_recovery_receipt() returns trigger language plpgsql as $$
begin
 if new.operation_id=fixture.id(3000) and new.purchase_id=fixture.id(2924) then
   raise exception 'Fallo ficticio después de una recuperación inicial' using errcode='P0001';
 end if;
 return new;
end $$;
create trigger fixture_fail_recovery_receipt before insert on public.reminder_obligation_applications for each row execute function fixture.fail_recovery_receipt();
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.expect_error('Fallo tras recuperación revierte toda la recepción','P0001',$$ select fixture.confirm_receipt(3000,150,jsonb_build_array(fixture.target(2603,2703,2614,20),fixture.target(2904,2924,2914,50)),fixture.preview_receipt(150,jsonb_build_array(fixture.target(2603,2703,2614,20),fixture.target(2904,2924,2914,50)))) $$);
select fixture.assert_true(not exists(select 1 from public.reminder_financial_operations where id=fixture.id(3000))
 and not exists(select 1 from public.reminder_payment_receipts where operation_id=fixture.id(3000))
 and not exists(select 1 from public.reminder_shared_payments where operation_id=fixture.id(3000))
 and not exists(select 1 from public.reminder_obligation_applications where operation_id=fixture.id(3000))
 and not exists(select 1 from public.reminder_fund_allocations where operation_id=fixture.id(3000)), 'Rollback no consume adelantos ni registra depósito parcial');
reset role;
drop trigger fixture_fail_recovery_receipt on public.reminder_obligation_applications;
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.confirm_receipt(3002,150,jsonb_build_array(fixture.target(2904,2924,2914,50),fixture.target(2902,2922,2912,35),fixture.target(2603,2703,2614,20)),
 fixture.preview_receipt(150,jsonb_build_array(fixture.target(2904,2924,2914,50),fixture.target(2902,2922,2912,35),fixture.target(2603,2703,2614,20))));
select fixture.assert_true((select sum(amount)=105 from public.reminder_shared_payments where receipt_id=fixture.receipt_id(3002))
 and (select sum(amount)=50 from public.reminder_fund_allocations where operation_id=fixture.id(3002) and destination_type='recovery')
 and not exists(select 1 from public.reminder_card_applications where operation_id=fixture.id(3002))
 and (fixture.preview_distribution(fixture.receipt_id(3002),'[]')->>'available_cents')='4500','Recepción 150; 105 aplicados, 50 recuperados, remanente 45');
-- Pagar sólo con la parte no recuperada de la primera aplicación de C/D.
select public.reminder_pay_card(fixture.id(1),fixture.id(3003),fixture.id(2904),fixture.id(2924),fixture.id(2914),1,
 (select id from public.reminder_obligation_applications where operation_id=fixture.id(3002) and purchase_id=fixture.id(2924)),20,'2020-03-21','Abono ficticio');
select fixture.assert_true(public.reminder_pay_card(fixture.id(1),fixture.id(3003),fixture.id(2904),fixture.id(2924),fixture.id(2914),1,
 (select id from public.reminder_obligation_applications where operation_id=fixture.id(3002) and purchase_id=fixture.id(2924)),20,'2020-03-21','Abono ficticio')=(select result from public.reminder_financial_operations where id=fixture.id(3003)), 'Reintento de abono real no duplica destino');
select fixture.expect_error('No reutiliza recuperación','22023',$$ select public.reminder_pay_card(fixture.id(1),fixture.id(3004),fixture.id(2904),fixture.id(2924),fixture.id(2914),1,(select id from public.reminder_obligation_applications where operation_id=fixture.id(3002) and purchase_id=fixture.id(2924)),1,'2020-03-21','Otro') $$);
select fixture.expect_error('Reversión de dinero destinado a TC','23503',$$ select public.reminder_reverse_application(fixture.id(1),fixture.id(3005),(select id from public.reminder_obligation_applications where operation_id=fixture.id(3002) and purchase_id=fixture.id(2924)),'Corrección') $$);
select public.reminder_reverse_application(fixture.id(1),fixture.id(3006),(select id from public.reminder_obligation_applications where operation_id=fixture.id(3002) and purchase_id=fixture.id(2703)),'Corrección ficticia');
select fixture.assert_true((fixture.preview_distribution(fixture.receipt_id(3002),'[]')->>'available_cents')='6500'
 and (select sum(amount)=20 from public.reminder_fund_allocations where reversal_operation_id=fixture.id(3006) and destination_type='recovery')
 and (select sum(amount)=30 from public.reminder_fund_allocations where operation_id=fixture.id(3002) and destination_type='recovery' and reversed_at is null),'Reversión revoca recuperación y devuelve 20 al remanente');
select fixture.assert_true(public.reminder_reverse_application(fixture.id(1),fixture.id(3006),(select id from public.reminder_obligation_applications where operation_id=fixture.id(3002) and purchase_id=fixture.id(2703)),'Corrección ficticia')=(select result from public.reminder_financial_operations where id=fixture.id(3006)),'Reintento reversión idempotente');
select fixture.confirm_distribution(3007,fixture.receipt_id(3002),jsonb_build_array(fixture.target(2603,2703,2614,20)),fixture.preview_distribution(fixture.receipt_id(3002),jsonb_build_array(fixture.target(2603,2703,2614,20))));
select fixture.assert_true((select sum(amount)=20 from public.reminder_fund_allocations where operation_id=fixture.id(3007) and destination_type='recovery')
 and (fixture.preview_distribution(fixture.receipt_id(3002),'[]')->>'available_cents')='4500','Distribución posterior recupera de nuevo el adelanto liberado');
select fixture.expect_error('Reversión rechazada por cuota posterior','23503',$$ select public.reminder_reverse_application(fixture.id(1),fixture.id(3008),(select id from public.reminder_obligation_applications where operation_id=fixture.id(2802) and installment_number=1),'Corrección') $$);
select public.reminder_direct_participant_payment(fixture.id(1),fixture.id(3009),fixture.id(2904),fixture.id(2924),fixture.id(2914),fixture.id(21),10,'2020-03-22','Pago directo posterior');
select fixture.assert_true((select sum(amount)=10 from public.reminder_obligation_applications where operation_id=fixture.id(3009))
 and (select sum(amount)=10 from public.reminder_card_applications where operation_id=fixture.id(3009))
 and not exists(select 1 from public.reminder_payment_receipts where operation_id=fixture.id(3009)),'Pago directo posterior de responsable distribuido sin ingreso bancario ficticio');
select fixture.assert_true(public.reminder_direct_participant_payment(fixture.id(1),fixture.id(3009),fixture.id(2904),fixture.id(2924),fixture.id(2914),fixture.id(21),10,'2020-03-22','Pago directo posterior')=(select result from public.reminder_financial_operations where id=fixture.id(3009)),'Reintento de pago directo idempotente');
select fixture.confirm_receipt(3020,15,jsonb_build_array(fixture.target(2903,2923,2913,10)),fixture.preview_receipt(15,jsonb_build_array(fixture.target(2903,2923,2913,10))));
reset role;
create function fixture.expect_card_reversal_conflict(statement text) returns jsonb language plpgsql as $$
begin
 perform fixture.expect_error('Reversión concurrente después de pago a TC','23503',statement);
 return jsonb_build_object('rejected',true);
end $$;
