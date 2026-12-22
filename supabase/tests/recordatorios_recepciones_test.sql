\set ON_ERROR_STOP on
do $$
begin
  if current_database() <> 'recordatorios_validation' or current_user <> 'fixture_admin'
    or inet_server_addr() is not null or current_setting('listen_addresses') <> ''
    or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then
    raise exception 'Se requiere la base descartable de Recordatorios.';
  end if;
end $$;
\ir ../recordatorios_recepciones.sql

insert into public.reminder_shared_cases(id, owner_id, title, case_type) values
  (fixture.id(2601), fixture.id(1), 'Cuotas ficticias recepción', 'installment'),
  (fixture.id(2602), fixture.id(1), 'Compartida ficticia recepción', 'shared'),
  (fixture.id(2603), fixture.id(1), 'Adelanto ficticio', 'installment'),
  (fixture.id(2604), fixture.id(1), 'Concurrente tradicional primero', 'installment'),
  (fixture.id(2605), fixture.id(1), 'Concurrente recepción primero', 'installment');
insert into public.reminder_case_participants(id, owner_id, case_id, name) values
  (fixture.id(2611), fixture.id(1), fixture.id(2601), 'Ana ficticia'),
  (fixture.id(2612), fixture.id(1), fixture.id(2602), 'Luis ficticio'),
  (fixture.id(2613), fixture.id(1), fixture.id(2602), 'Otra persona ficticia'),
  (fixture.id(2614), fixture.id(1), fixture.id(2603), 'Responsable ficticio'),
  (fixture.id(2615), fixture.id(1), fixture.id(2604), 'Responsable ficticio'),
  (fixture.id(2616), fixture.id(1), fixture.id(2605), 'Responsable ficticio');
insert into public.reminder_shared_purchases
  (id, owner_id, case_id, card_id, description, amount, purchase_date, first_opportunity, second_opportunity, installment_count, first_installment_date)
values
  (fixture.id(2701),fixture.id(1),fixture.id(2601),fixture.id(21),'Compra A',101.01,'2020-01-10','2020-01-31','2020-02-29',3,'2020-01-31'),
  (fixture.id(2702),fixture.id(1),fixture.id(2602),fixture.id(21),'Compra B',100,'2020-01-10','2020-01-15','2020-01-30',1,'2020-01-15'),
  (fixture.id(2703),fixture.id(1),fixture.id(2603),fixture.id(21),'Compra C',50,'2020-01-10','2020-01-31','2020-02-29',1,'2020-01-31'),
  (fixture.id(2704),fixture.id(1),fixture.id(2604),fixture.id(21),'Compra D',100,'2020-01-10','2020-01-31','2020-02-29',1,'2020-01-31'),
  (fixture.id(2705),fixture.id(1),fixture.id(2605),fixture.id(21),'Compra E',100,'2020-01-10','2020-01-31','2020-02-29',1,'2020-01-31');
insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount) values
  (fixture.id(1),fixture.id(2701),fixture.id(2611),101.01),
  (fixture.id(1),fixture.id(2702),fixture.id(2612),50),
  (fixture.id(1),fixture.id(2702),fixture.id(2613),50),
  (fixture.id(1),fixture.id(2703),fixture.id(2614),50),
  (fixture.id(1),fixture.id(2704),fixture.id(2615),100),
  (fixture.id(1),fixture.id(2705),fixture.id(2616),100);
insert into public.reminder_financial_operations(owner_id,id,operation_type,request_hash)
  values(fixture.id(1),fixture.id(2710),'advance','adelanto ficticio');
insert into public.reminder_fund_allocations(id,owner_id,case_id,amount,allocated_at,destination_type,card_id,source_type,operation_id,purchase_id,participant_id,installment_number)
  values(fixture.id(2711),fixture.id(1),fixture.id(2603),20,'2020-01-31','card',fixture.id(21),'owner_advance',fixture.id(2710),fixture.id(2703),fixture.id(2614),1);
insert into public.reminder_card_applications(owner_id,case_id,fund_allocation_id,purchase_id,participant_id,installment_number,card_id,amount,operation_id,origin,source_type)
  values(fixture.id(1),fixture.id(2603),fixture.id(2711),fixture.id(2703),fixture.id(2614),1,fixture.id(21),20,fixture.id(2710),'confirmed','owner_advance');

create function fixture.target(c integer,p integer,u integer,a numeric) returns jsonb language sql immutable as $$
  select jsonb_build_object('case_id',fixture.id(c),'purchase_id',fixture.id(p),'participant_id',fixture.id(u),'amount',a)
$$;
create function fixture.preview_receipt(amount numeric, targets jsonb, account integer default 11, owner_number integer default 1)
returns jsonb language sql stable as $$
  select public.reminder_preview_receipt(fixture.id(owner_number),fixture.id(account),'Depositante ficticio',amount,'2020-03-20','Recepción ficticia',targets)
$$;
create function fixture.confirm_receipt(operation integer, amount numeric, targets jsonb, preview jsonb)
returns jsonb language sql as $$
  select public.reminder_confirm_receipt(fixture.id(1),fixture.id(operation),fixture.id(11),'Depositante ficticio',amount,'2020-03-20','Recepción ficticia',targets,preview)
$$;
create function fixture.receipt_id(operation integer) returns uuid language sql stable as $$
  select (result->>'receipt_id')::uuid from public.reminder_financial_operations where owner_id=fixture.id(1) and id=fixture.id(operation)
$$;
create table fixture.receipt_previews(name text primary key, plan jsonb);
grant select,insert on fixture.receipt_previews to authenticated;

select fixture.assert_true(not has_function_privilege('anon','public.reminder_confirm_receipt(uuid,uuid,uuid,text,numeric,date,text,jsonb,jsonb)','EXECUTE')
  and not has_function_privilege('anon','public.reminder_preview_receipt(uuid,uuid,text,numeric,date,text,jsonb)','EXECUTE')
  and has_function_privilege('authenticated','public.reminder_confirm_receipt(uuid,uuid,uuid,text,numeric,date,text,jsonb,jsonb)','EXECUTE')
  and not has_function_privilege('authenticated','public.reminder_receipt_plan(jsonb)','EXECUTE'),'RPC autenticadas y cálculo interno privado');

set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text,false);
insert into fixture.receipt_previews values('empty',fixture.preview_receipt(100,'[]'));
select fixture.assert_true((select plan->>'remaining_cents'='10000' and plan->>'applied_cents'='0' from fixture.receipt_previews where name='empty')
  and not exists(select 1 from public.reminder_payment_receipts where notes='Recepción ficticia'),'Vista previa sin escrituras');
select fixture.confirm_receipt(2801,100,'[]',(select plan from fixture.receipt_previews where name='empty'));
select fixture.assert_true((select amount=100 and payer_name='Depositante ficticio' from public.reminder_payment_receipts where id=fixture.receipt_id(2801))
  and not exists(select 1 from public.reminder_shared_payments where receipt_id=fixture.receipt_id(2801)),'Recepción sin destinos conserva 100%');
insert into fixture.receipt_previews values('partial',fixture.preview_receipt(20,jsonb_build_array(fixture.target(2601,2701,2611,20))));
select fixture.confirm_receipt(2802,20,jsonb_build_array(fixture.target(2601,2701,2611,20)),(select plan from fixture.receipt_previews where name='partial'));
select fixture.assert_true((select count(*)=1 and sum(amount)=20 from public.reminder_obligation_applications where operation_id=fixture.id(2802) and installment_number=1),
  'Recepción parcial primera cuota');
insert into fixture.receipt_previews values('multi',fixture.preview_receipt(80,jsonb_build_array(fixture.target(2602,2702,2612,25),fixture.target(2601,2701,2611,40))));
select fixture.assert_true((select plan->>'applied_cents'='6500' and plan->>'remaining_cents'='1500'
  and plan->'applications'->0->>'covered_before_cents'='2000'
  and plan->'applications'->0->>'amount_cents'='1367'
  and plan->'applications'->1->>'amount_cents'='2633'
  and plan->'applications'->1->>'due_date'='2020-02-29' from fixture.receipt_previews where name='multi'),
  'Primera cuota parcial, avance a siguiente en misma operación, fecha y remanente');
select fixture.confirm_receipt(2803,80,jsonb_build_array(fixture.target(2601,2701,2611,40),fixture.target(2602,2702,2612,25)),(select plan from fixture.receipt_previews where name='multi'));
select fixture.assert_true((select count(*)=2 and sum(amount)=65 from public.reminder_shared_payments where receipt_id=fixture.receipt_id(2803))
  and (select count(*)=3 and sum(amount)=65 from public.reminder_obligation_applications where operation_id=fixture.id(2803))
  and (select payer_name='Depositante ficticio' from public.reminder_payment_receipts where id=fixture.receipt_id(2803))
  and not exists(select 1 from public.reminder_fund_allocations where operation_id=fixture.id(2803))
  and not exists(select 1 from public.reminder_card_applications where operation_id=fixture.id(2803)), 'Reparto entre casos y pago por otro sin abono real a tarjeta');
select fixture.assert_true(fixture.confirm_receipt(2803,80,jsonb_build_array(fixture.target(2602,2702,2612,25),fixture.target(2601,2701,2611,40)),(select plan from fixture.receipt_previews where name='multi'))
  = (select result from public.reminder_financial_operations where id=fixture.id(2803)), 'Reintento devuelve resultado original pese a cambio de saldos');
select fixture.expect_error('Clave reutilizada con datos distintos','22023',$$ select fixture.confirm_receipt(2803,81,jsonb_build_array(fixture.target(2601,2701,2611,40),fixture.target(2602,2702,2612,25)),(select plan from fixture.receipt_previews where name='multi')) $$);
insert into fixture.receipt_previews values('stale',fixture.preview_receipt(25,jsonb_build_array(fixture.target(2601,2701,2611,25))));
select fixture.confirm_receipt(2804,10,jsonb_build_array(fixture.target(2601,2701,2611,10)),fixture.preview_receipt(10,jsonb_build_array(fixture.target(2601,2701,2611,10))));
insert into fixture.receipt_previews values('changed',fixture.confirm_receipt(2805,25,jsonb_build_array(fixture.target(2601,2701,2611,25)),(select plan from fixture.receipt_previews where name='stale')));
select fixture.assert_true((select plan->>'status'='review_required' and plan->'preview'->'applications'->0->>'installment_number'='3' from fixture.receipt_previews where name='changed')
  and not exists(select 1 from public.reminder_financial_operations where id=fixture.id(2805)), 'Confirmación desactualizada devuelve reparto nuevo sin escrituras');
select fixture.confirm_receipt(2805,25,jsonb_build_array(fixture.target(2601,2701,2611,25)),(select plan->'preview' from fixture.receipt_previews where name='changed'));
select fixture.assert_true((select sum(amount)=25 from public.reminder_obligation_applications where operation_id=fixture.id(2805) and installment_number=3),'Nueva confirmación aplica reparto actualizado');
select fixture.assert_true((fixture.preview_receipt(100,jsonb_build_array(fixture.target(2601,2701,2611,100)))->>'remaining_cents')='9399','Exceso sobre deuda queda como remanente');

select fixture.assert_true((fixture.preview_receipt(10,jsonb_build_array(fixture.target(1001,1203,1101,10)))->>'status')='ready','Cobertura histórica completamente atribuida permite saldo pendiente');
select fixture.assert_true((fixture.preview_receipt(10,jsonb_build_array(fixture.target(32,52,43,10)))->>'status')='reconciliation_required','Aporte tradicional sin reconstruir exige conciliación');
select fixture.assert_true((fixture.preview_receipt(25,jsonb_build_array(fixture.target(2602,2702,2612,5),fixture.target(2603,2703,2614,20)))->>'recovered_cents')='2000'
  and not exists(select 1 from public.reminder_financial_operations where id=fixture.id(2806)), 'Vista previa incorpora recuperación de adelanto propio sin escrituras');
select fixture.expect_error('Cuenta ajena','42501',$$ select fixture.preview_receipt(10,'[]',12) $$);
select fixture.expect_error('Propietario ajeno','42501',$$ select fixture.preview_receipt(10,'[]',12,2) $$);
select fixture.expect_error('Compra de otro propietario','42501',$$ select fixture.preview_receipt(10,jsonb_build_array(fixture.target(33,53,44,10))) $$);
select fixture.expect_error('Participante de otro caso','42501',$$ select fixture.preview_receipt(10,jsonb_build_array(fixture.target(2601,2701,2612,10))) $$);
select fixture.expect_error('El cliente no elige cuota','22023',$$ select fixture.preview_receipt(10,jsonb_build_array(fixture.target(2601,2701,2611,10)||'{"installment_number":3}')) $$);
select fixture.expect_error('Fracción de centavo en destino','22023',$$ select fixture.preview_receipt(10,jsonb_build_array(fixture.target(2601,2701,2611,1.001))) $$);
select fixture.expect_error('Fracción de centavo en recepción','22023',$$ select fixture.preview_receipt(10.001,'[]') $$);
select fixture.expect_error('Solicitudes exceden monto recibido','22023',$$ select fixture.preview_receipt(10,jsonb_build_array(fixture.target(2601,2701,2611,11))) $$);
select fixture.expect_error('Duplicar objetivo','22023',$$ select fixture.preview_receipt(20,jsonb_build_array(fixture.target(2601,2701,2611,10),fixture.target(2601,2701,2611,10))) $$);
reset role;

create function fixture.fail_receipt_application() returns trigger language plpgsql as $$
begin
  if new.operation_id=fixture.id(2810) and new.purchase_id=fixture.id(2702) then
    raise exception 'Fallo ficticio después de insertar recepción y aportes' using errcode='P0001';
  end if;
  return new;
end $$;
create trigger fixture_fail_receipt_application before insert on public.reminder_obligation_applications
  for each row execute function fixture.fail_receipt_application();
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
insert into fixture.receipt_previews values('rollback',fixture.preview_receipt(10,jsonb_build_array(fixture.target(2601,2701,2611,5),fixture.target(2602,2702,2613,5))));
select fixture.expect_error('Fallo intermedio revierte la recepción completa','P0001',$$ select fixture.confirm_receipt(2810,10,jsonb_build_array(fixture.target(2601,2701,2611,5),fixture.target(2602,2702,2613,5)),(select plan from fixture.receipt_previews where name='rollback')) $$);
select fixture.assert_true(not exists(select 1 from public.reminder_financial_operations where id=fixture.id(2810))
  and not exists(select 1 from public.reminder_payment_receipts where operation_id=fixture.id(2810))
  and not exists(select 1 from public.reminder_shared_payments where operation_id=fixture.id(2810))
  and not exists(select 1 from public.reminder_obligation_applications where operation_id=fixture.id(2810)), 'Ausencia de filas parciales');
reset role;
drop trigger fixture_fail_receipt_application on public.reminder_obligation_applications;
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.confirm_receipt(2810,10,jsonb_build_array(fixture.target(2601,2701,2611,5),fixture.target(2602,2702,2613,5)),(select plan from fixture.receipt_previews where name='rollback'));
select fixture.assert_true((select count(*)=2 and sum(amount)=10 from public.reminder_obligation_applications where operation_id=fixture.id(2810)),'Reintento tras rollback confirma ambas asignaciones');
insert into fixture.receipt_previews values
  ('concurrent_legacy',fixture.preview_receipt(80,jsonb_build_array(fixture.target(2604,2704,2615,80)))),
  ('concurrent_receipt',fixture.preview_receipt(80,jsonb_build_array(fixture.target(2605,2705,2616,80))));
reset role;
create function fixture.expect_legacy_receipt_conflict(statement text) returns jsonb language plpgsql as $$
begin
  perform fixture.expect_error('Aporte tradicional sobre participante distribuido','23503',statement);
  return jsonb_build_object('rejected',true);
end $$;
