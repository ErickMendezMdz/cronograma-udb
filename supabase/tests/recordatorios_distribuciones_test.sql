\set ON_ERROR_STOP on
do $$
begin
  if current_database() <> 'recordatorios_validation' or current_user <> 'fixture_admin'
    or inet_server_addr() is not null or current_setting('listen_addresses') <> ''
    or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then
    raise exception 'Se requiere la base descartable de Recordatorios.';
  end if;
end $$;
\ir ../recordatorios_distribuciones.sql

insert into public.reminder_shared_cases(id,owner_id,title,case_type) values
  (fixture.id(2901),fixture.id(1),'Distribución posterior A','installment'),
  (fixture.id(2902),fixture.id(1),'Distribución posterior B','installment'),
  (fixture.id(2903),fixture.id(1),'Distribución concurrente A','installment'),
  (fixture.id(2904),fixture.id(1),'Distribución concurrente B','installment');
insert into public.reminder_case_participants(id,owner_id,case_id,name) values
  (fixture.id(2911),fixture.id(1),fixture.id(2901),'Persona ficticia A'),
  (fixture.id(2912),fixture.id(1),fixture.id(2902),'Persona ficticia B'),
  (fixture.id(2913),fixture.id(1),fixture.id(2903),'Persona ficticia C'),
  (fixture.id(2914),fixture.id(1),fixture.id(2904),'Persona ficticia D');
insert into public.reminder_shared_purchases
  (id,owner_id,case_id,card_id,description,amount,purchase_date,first_opportunity,second_opportunity,installment_count,first_installment_date)
values
  (fixture.id(2921),fixture.id(1),fixture.id(2901),fixture.id(21),'Compra A',200,'2020-01-10','2020-01-31','2020-02-29',4,'2020-01-31'),
  (fixture.id(2922),fixture.id(1),fixture.id(2902),fixture.id(21),'Compra B',200,'2020-01-10','2020-01-31','2020-02-29',4,'2020-01-31'),
  (fixture.id(2923),fixture.id(1),fixture.id(2903),fixture.id(21),'Compra C',200,'2020-01-10','2020-01-31','2020-02-29',2,'2020-01-31'),
  (fixture.id(2924),fixture.id(1),fixture.id(2904),fixture.id(21),'Compra D',200,'2020-01-10','2020-01-31','2020-02-29',2,'2020-01-31');
insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount) values
  (fixture.id(1),fixture.id(2921),fixture.id(2911),200),
  (fixture.id(1),fixture.id(2922),fixture.id(2912),200),
  (fixture.id(1),fixture.id(2923),fixture.id(2913),200),
  (fixture.id(1),fixture.id(2924),fixture.id(2914),200);

create function fixture.preview_distribution(receipt uuid, targets jsonb, owner_number integer default 1)
returns jsonb language sql stable as $$
  select public.reminder_preview_distribution(fixture.id(owner_number),receipt,targets)
$$;
create function fixture.confirm_distribution(operation integer, receipt uuid, targets jsonb, preview jsonb)
returns jsonb language sql as $$
  select public.reminder_confirm_distribution(fixture.id(1),fixture.id(operation),receipt,targets,preview)
$$;
create table fixture.distribution_previews(name text primary key, plan jsonb);
grant select,insert on fixture.distribution_previews to authenticated;
select fixture.assert_true(not has_function_privilege('anon','public.reminder_preview_distribution(uuid,uuid,jsonb)','EXECUTE')
  and not has_function_privilege('anon','public.reminder_confirm_distribution(uuid,uuid,uuid,jsonb,jsonb)','EXECUTE')
  and has_function_privilege('authenticated','public.reminder_preview_distribution(uuid,uuid,jsonb)','EXECUTE')
  and has_function_privilege('authenticated','public.reminder_confirm_distribution(uuid,uuid,uuid,jsonb,jsonb)','EXECUTE')
  and not has_function_privilege('authenticated','public.reminder_distribution_plan(jsonb)','EXECUTE')
  and not has_function_privilege('authenticated','public.reminder_apply_receipt_plan(uuid,uuid,uuid,jsonb)','EXECUTE'),
  'Distribuciones autenticadas; cálculo y escritura internos protegidos');

set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.confirm_receipt(2930,150,'[]',fixture.preview_receipt(150,'[]'));
insert into fixture.distribution_previews values
  ('first',fixture.preview_distribution(fixture.receipt_id(2930),jsonb_build_array(fixture.target(2902,2922,2912,45),fixture.target(2901,2921,2911,80)))),
  ('second_old',fixture.preview_distribution(fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,25))));
select fixture.assert_true((select plan->>'available_cents'='15000' and plan->>'applied_cents'='12500'
  and plan->>'remaining_cents'='2500' and plan->>'received_cents'='15000'
  and plan->'applications'->0->>'amount_cents'='5000' and plan->'applications'->1->>'amount_cents'='3000'
  and plan->'applications'->2->>'amount_cents'='4500' from fixture.distribution_previews where name='first')
  and not exists(select 1 from public.reminder_shared_payments where receipt_id=fixture.receipt_id(2930)),
  'Vista previa de 150 sin asignaciones reparte 125 y conserva 25 sin escrituras');
select fixture.confirm_distribution(2931,fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,80),fixture.target(2902,2922,2912,45)),(select plan from fixture.distribution_previews where name='first'));
select fixture.assert_true((select count(*)=2 and sum(amount)=125 from public.reminder_shared_payments where receipt_id=fixture.receipt_id(2930))
  and (select count(*)=3 and sum(amount)=125 from public.reminder_obligation_applications where operation_id=fixture.id(2931))
  and (select operation_type='distribution' from public.reminder_financial_operations where id=fixture.id(2931))
  and (select count(*)=1 and sum(amount)=150 from public.reminder_payment_receipts where id=fixture.receipt_id(2930) and operation_id=fixture.id(2930))
  and not exists(select 1 from public.reminder_payment_receipts where operation_id=fixture.id(2931))
  and not exists(select 1 from public.reminder_fund_allocations where operation_id=fixture.id(2931))
  and not exists(select 1 from public.reminder_card_applications where operation_id=fixture.id(2931)), '125 aplicados al depósito original sin nuevo depósito ni abono a TC');
insert into fixture.distribution_previews values('second_updated',
  fixture.confirm_distribution(2932,fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,25)),(select plan from fixture.distribution_previews where name='second_old')));
select fixture.assert_true((select plan->>'status'='review_required' and plan->'preview'->>'available_cents'='2500'
  and plan->'preview'->'applications'->0->>'installment_number'='2'
  and plan->'preview'->'applications'->0->>'amount_cents'='2000'
  and plan->'preview'->'applications'->1->>'installment_number'='3'
  and plan->'preview'->'applications'->1->>'amount_cents'='500'
  from fixture.distribution_previews where name='second_updated')
  and not exists(select 1 from public.reminder_financial_operations where id=fixture.id(2932)), 'Cambio de cuota y remanente obliga a revisar la propuesta');
select fixture.assert_true((fixture.preview_distribution(fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,25.01)))->>'status')='insufficient_remaining',
  'Solicitud superior al remanente por un centavo se rechaza');
insert into fixture.distribution_previews values('too_much',fixture.preview_distribution(fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,25.01))));
select fixture.assert_true((fixture.confirm_distribution(2933,fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,25.01)),(select plan from fixture.distribution_previews where name='too_much'))->>'status')='insufficient_remaining'
  and not exists(select 1 from public.reminder_financial_operations where id=fixture.id(2933)), 'Confirmación de importe excesivo no escribe filas');
select fixture.confirm_distribution(2932,fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,25)),(select plan->'preview' from fixture.distribution_previews where name='second_updated'));
select fixture.assert_true((fixture.preview_distribution(fixture.receipt_id(2930),'[]')->>'remaining_cents')='0'
  and (select count(*)=3 and sum(amount)=150 from public.reminder_shared_payments where receipt_id=fixture.receipt_id(2930))
  and (select count(*)=1 and sum(amount)=150 from public.reminder_payment_receipts where id=fixture.receipt_id(2930)), 'Segundo reparto de 25 agota el remanente sin duplicar depósito');
select fixture.assert_true(fixture.confirm_distribution(2931,fixture.receipt_id(2930),jsonb_build_array(fixture.target(2902,2922,2912,45),fixture.target(2901,2921,2911,80)),(select plan from fixture.distribution_previews where name='first'))
  = (select result from public.reminder_financial_operations where id=fixture.id(2931)), 'Reintento devuelve resultado original después de un segundo reparto');
select fixture.expect_error('Clave de distribución con otros datos','22023',$$ select fixture.confirm_distribution(2931,fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,1)),(select plan from fixture.distribution_previews where name='first')) $$);
select fixture.expect_error('Clave de recepción reutilizada','22023',$$ select fixture.confirm_distribution(2930,fixture.receipt_id(2930),'[]',fixture.preview_distribution(fixture.receipt_id(2930),'[]')) $$);
select fixture.expect_error('Recepción de otro propietario','42501',$$ select fixture.preview_distribution(fixture.id(202),'[]') $$);
select fixture.expect_error('Confirmación de recepción ajena','42501',$$ select fixture.confirm_distribution(2934,fixture.id(202),'[]','{}') $$);
select fixture.expect_error('Identidad ajena','42501',$$ select fixture.preview_distribution(fixture.id(202),'[]',2) $$);
select fixture.expect_error('Destino de otro propietario','42501',$$ select fixture.preview_distribution(fixture.receipt_id(2930),jsonb_build_array(fixture.target(33,53,44,1))) $$);
select fixture.expect_error('Participante de otro caso','42501',$$ select fixture.preview_distribution(fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2912,1))) $$);
select fixture.expect_error('Importe fraccionario','22023',$$ select fixture.preview_distribution(fixture.receipt_id(2930),jsonb_build_array(fixture.target(2901,2921,2911,0.001))) $$);

-- Una segunda recepción contiene asignación inicial; los destinos posteriores reutilizan el saldo.
select fixture.confirm_receipt(2940,50,jsonb_build_array(fixture.target(2901,2921,2911,10)),fixture.preview_receipt(50,jsonb_build_array(fixture.target(2901,2921,2911,10))));
insert into fixture.distribution_previews values('rollback',fixture.preview_distribution(fixture.receipt_id(2940),jsonb_build_array(fixture.target(2901,2921,2911,10),fixture.target(2902,2922,2912,10))));
select fixture.assert_true((select plan->>'available_cents'='4000' and plan->>'remaining_cents'='2000' from fixture.distribution_previews where name='rollback'), 'El remanente descuenta la distribución inicial');
select fixture.assert_true((fixture.preview_distribution(fixture.receipt_id(2940),jsonb_build_array(fixture.target(2603,2703,2614,10)))->>'recovered_cents')='1000'
  and (fixture.preview_distribution(fixture.receipt_id(2940),jsonb_build_array(fixture.target(2604,2704,2615,10)))->>'status')='reconciliation_required',
  'Distribución posterior conserva los estados de recuperación y conciliación');
reset role;
create table fixture.distribution_receipt_before as select * from public.reminder_payment_receipts where id=fixture.receipt_id(2940);
grant select on fixture.distribution_receipt_before to authenticated;
create function fixture.fail_distribution_application() returns trigger language plpgsql as $$
begin
  if new.operation_id=fixture.id(2941) and new.purchase_id=fixture.id(2922) then
    raise exception 'Fallo ficticio en segunda aplicación de distribución' using errcode='P0001';
  end if;
  return new;
end $$;
create trigger fixture_fail_distribution_application before insert on public.reminder_obligation_applications
  for each row execute function fixture.fail_distribution_application();
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.expect_error('Fallo intermedio en distribución','P0001',$$ select fixture.confirm_distribution(2941,fixture.receipt_id(2940),jsonb_build_array(fixture.target(2901,2921,2911,10),fixture.target(2902,2922,2912,10)),(select plan from fixture.distribution_previews where name='rollback')) $$);
select fixture.assert_true((select to_jsonb(r) from public.reminder_payment_receipts r where id=fixture.receipt_id(2940))=(select to_jsonb(r) from fixture.distribution_receipt_before r)
  and (select count(*)=1 and sum(amount)=10 from public.reminder_shared_payments where receipt_id=fixture.receipt_id(2940))
  and not exists(select 1 from public.reminder_obligation_applications where operation_id=fixture.id(2941))
  and not exists(select 1 from public.reminder_financial_operations where id=fixture.id(2941))
  and (fixture.preview_distribution(fixture.receipt_id(2940),'[]')->>'available_cents')='4000', 'Rollback conserva recepción, distribución inicial y remanente');
reset role;
drop trigger fixture_fail_distribution_application on public.reminder_obligation_applications;
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.confirm_distribution(2941,fixture.receipt_id(2940),jsonb_build_array(fixture.target(2901,2921,2911,10),fixture.target(2902,2922,2912,10)),(select plan from fixture.distribution_previews where name='rollback'));
select fixture.assert_true((fixture.preview_distribution(fixture.receipt_id(2940),'[]')->>'available_cents')='2000'
  and (select to_jsonb(r) from public.reminder_payment_receipts r where id=fixture.receipt_id(2940))=(select to_jsonb(r) from fixture.distribution_receipt_before r), 'Reintento confirma sin alterar depósito original');

select fixture.confirm_receipt(2950,100,'[]',fixture.preview_receipt(100,'[]'));
insert into fixture.distribution_previews values
  ('concurrent_a',fixture.preview_distribution(fixture.receipt_id(2950),jsonb_build_array(fixture.target(2903,2923,2913,80)))),
  ('concurrent_b',fixture.preview_distribution(fixture.receipt_id(2950),jsonb_build_array(fixture.target(2904,2924,2914,70))));
reset role;
