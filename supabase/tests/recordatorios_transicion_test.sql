\set ON_ERROR_STOP on
do $$ begin
 if current_database()<>'recordatorios_validation' or current_user<>'fixture_admin' or inet_server_addr() is not null or current_setting('listen_addresses')<>'' or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then raise exception 'Base descartable requerida'; end if;
end $$;
\ir ../recordatorios_lecturas_financieras.sql
\ir ../recordatorios_transicion.sql
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.expect_error('Pestaña antigua no puede crear aportes','42501',$$ insert into public.reminder_shared_payments(owner_id,case_id,participant_id,amount,paid_at) values(fixture.id(1),fixture.id(32),fixture.id(43),10,'2020-03-20') $$);
select fixture.expect_error('Pestaña antigua no puede alterar aportes','42501',$$ update public.reminder_shared_payments set amount=1 where owner_id=fixture.id(1) $$);
select fixture.expect_error('Pestaña antigua no puede borrar destinos','42501',$$ delete from public.reminder_fund_allocations where owner_id=fixture.id(1) $$);
select fixture.expect_error('Pestaña antigua no puede alterar calendarios','42501',$$ update public.reminder_shared_purchases set installment_count=1 where owner_id=fixture.id(1) $$);
select fixture.expect_error('Pestaña antigua no puede cambiar responsabilidades','42501',$$ update public.reminder_purchase_shares set amount=0 where owner_id=fixture.id(1) $$);
select fixture.expect_error('Pestaña antigua no puede borrar cuenta','42501',$$ delete from public.reminder_savings_accounts where owner_id=fixture.id(1) $$);
select fixture.assert_true((public.reminder_financial_snapshot(fixture.id(1))->'managed')::text like '%"recovered_cents"%', 'Resumen financiero vuelve a leer saldos vigentes');
select fixture.assert_true((select count(*)=1 from jsonb_array_elements(public.reminder_list_receipts(fixture.id(1),0)) t where t->>'id'=fixture.receipt_id(3002)::text and (t->>'amount')::numeric=150 and (t->>'assigned')::numeric=105 and (t->>'recovered')::numeric=50 and (t->>'card_paid')::numeric=20),'Historial recargado conserva depósito, asignaciones y recuperación');
select fixture.assert_true((select count(*)=0 from jsonb_array_elements(public.reminder_list_receipts(fixture.id(2),0))), 'Historial no expone dueño ajeno');
select public.reminder_manage_setup(fixture.id(1),'create_card','{"name":"Tarjeta ficticia nueva","bank":"Ficticio","cutDay":10,"dueDay":20}');
select public.reminder_manage_setup(fixture.id(1),'create_account','{"name":"Cuenta ficticia nueva","bank":"Ficticio","accountType":"savings"}');
select public.reminder_manage_setup(fixture.id(1),'create_case',jsonb_build_object(
 'caseType','shared','title','Caso nuevo RPC','notes','','participantNames',jsonb_build_array('A','B'),'purchase',jsonb_build_object(
 'description','Compra nueva','amount',100,'purchaseDate','2020-03-01','firstOpportunity','2020-03-15','secondOpportunity','2020-03-30','cardId',fixture.id(21))));
select fixture.assert_true((select count(*)=2 and sum(s.amount)=100 from public.reminder_purchase_shares s join public.reminder_shared_purchases p on p.id=s.purchase_id join public.reminder_shared_cases c on c.id=p.case_id where c.title='Caso nuevo RPC'),'Caso, participantes, compra y reparto creados en RPC');
select fixture.expect_error('Calendario protegido requiere conciliación','23503',$$ select public.reminder_manage_setup(fixture.id(1),'delete_purchase',jsonb_build_object('id',fixture.id(2924))) $$);
select fixture.call_payment(3010,10);
select fixture.assert_true((select amount=10 from public.reminder_shared_payments where id=fixture.created_payment(3010)),'Formulario tradicional sigue creando aporte por RPC tras cierre de permisos');
reset role;
