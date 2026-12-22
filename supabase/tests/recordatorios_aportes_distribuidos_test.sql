\set ON_ERROR_STOP on
\echo 'Comprobando destino local descartable'
do $$
begin
  if current_database() <> 'recordatorios_validation' or current_user <> 'fixture_admin'
    or inet_server_addr() is not null or current_setting('listen_addresses') <> ''
    or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data'
    or exists (select 1 from pg_tables where schemaname = 'public') then
    raise exception 'Este guion requiere un clúster descartable vacío creado por validate_recordatorios_migration.sh.';
  end if;
end $$;

-- Emulación mínima de los roles, auth.uid() y permisos por defecto de Supabase.
-- No consulta ni reproduce cuentas reales ni utiliza el servicio Auth.
create role anon nologin;
create role authenticated nologin;
create schema auth;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
grant usage on schema auth, public to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;
alter default privileges in schema public grant all on tables to anon, authenticated;

create schema fixture;
grant usage on schema fixture to authenticated;
create function fixture.id(n integer) returns uuid language sql immutable as $$
  select ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function fixture.assert_true(actual boolean, label text) returns void language plpgsql as $$
begin
  if actual is distinct from true then
    raise exception 'FALLO: %', label;
  end if;
  raise notice 'OK: %', label;
end $$;
create function fixture.expect_error(label text, expected_state text, statement text) returns void language plpgsql as $$
begin
  begin
    execute statement;
  exception when others then
    if sqlstate <> expected_state then
      raise exception 'FALLO: % esperaba %, recibió % (%).', label, expected_state, sqlstate, sqlerrm;
    end if;
    raise notice 'OK: % [%]', label, sqlstate;
    return;
  end;
  raise exception 'FALLO: % no produjo el error %', label, expected_state;
end $$;

\echo 'Esquema vigente y datos ficticios de dos propietarios'
\ir ../recordatorios_compras.sql

insert into auth.users values (fixture.id(1)), (fixture.id(2));
insert into public.reminder_savings_accounts (id, owner_id, name) values
  (fixture.id(11), fixture.id(1), 'Cuenta ficticia A'),
  (fixture.id(12), fixture.id(2), 'Cuenta ficticia B');
insert into public.reminder_credit_cards (id, owner_id, name, cut_day, due_day) values
  (fixture.id(21), fixture.id(1), 'Tarjeta ficticia A', 10, 20),
  (fixture.id(22), fixture.id(2), 'Tarjeta ficticia B', 10, 20);
insert into public.reminder_shared_cases (id, owner_id, title, case_type) values
  (fixture.id(31), fixture.id(1), 'Caso A', 'installment'),
  (fixture.id(32), fixture.id(1), 'Otro caso A', 'installment'),
  (fixture.id(33), fixture.id(2), 'Caso B', 'installment');
insert into public.reminder_case_participants (id, owner_id, case_id, name) values
  (fixture.id(41), fixture.id(1), fixture.id(31), 'Persona ficticia A'),
  (fixture.id(42), fixture.id(1), fixture.id(31), 'Otra persona ficticia A'),
  (fixture.id(43), fixture.id(1), fixture.id(32), 'Participante otro caso'),
  (fixture.id(44), fixture.id(2), fixture.id(33), 'Persona ficticia B');
insert into public.reminder_shared_purchases
  (id, owner_id, case_id, card_id, description, purchase_date, amount, first_opportunity, second_opportunity, installment_count, first_installment_date)
values
  (fixture.id(51), fixture.id(1), fixture.id(31), fixture.id(21), 'Compra A', '2020-01-01', 120, '2020-01-15', '2020-02-15', 2, '2020-01-15'),
  (fixture.id(52), fixture.id(1), fixture.id(32), fixture.id(21), 'Compra otro caso', '2020-01-01', 60, '2020-01-15', '2020-02-15', 2, '2020-01-15'),
  (fixture.id(53), fixture.id(2), fixture.id(33), fixture.id(22), 'Compra B', '2020-01-01', 60, '2020-01-15', '2020-02-15', 2, '2020-01-15');
insert into public.reminder_purchase_shares (owner_id, purchase_id, participant_id, amount) values
  (fixture.id(1), fixture.id(51), fixture.id(41), 60),
  (fixture.id(1), fixture.id(51), fixture.id(42), 60),
  (fixture.id(1), fixture.id(52), fixture.id(43), 60),
  (fixture.id(2), fixture.id(53), fixture.id(44), 60);
insert into public.reminder_shared_payments (id, owner_id, case_id, participant_id, amount, paid_at, account_id) values
  (fixture.id(61), fixture.id(1), fixture.id(31), fixture.id(41), 20, '2020-01-12', fixture.id(11)),
  (fixture.id(62), fixture.id(2), fixture.id(33), fixture.id(44), 10, '2020-01-12', fixture.id(12));
insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id) values
  (fixture.id(71), fixture.id(1), fixture.id(31), fixture.id(61), 10, '2020-01-13', 'card', fixture.id(21)),
  (fixture.id(72), fixture.id(2), fixture.id(33), fixture.id(62), 5, '2020-01-13', 'card', fixture.id(22));

-- Captura de los registros originales, incluidos importes, fechas y referencias.
create table fixture.before_payments as select * from public.reminder_shared_payments;
create table fixture.before_funds as select * from public.reminder_fund_allocations;

\echo 'Aplicando migración y comprobando que es reaplicable'
\ir ../recordatorios_aportes_distribuidos.sql
\ir ../recordatorios_aportes_distribuidos.sql

select fixture.assert_true((select count(*) = 2 from public.reminder_shared_payments)
  and not exists (
    select 1 from fixture.before_payments b left join public.reminder_shared_payments p using (id)
    where (to_jsonb(p) - array['receipt_id','operation_id','financial_owner_id']) is distinct from to_jsonb(b)
  ), 'Se conservan aportes anteriores');
select fixture.assert_true((select count(*) = 2 from public.reminder_fund_allocations)
  and not exists (
    select 1 from fixture.before_funds b left join public.reminder_fund_allocations f using (id)
    where (to_jsonb(f) - array['source_type','operation_id','purchase_id','participant_id','installment_number',
      'obligation_application_id','advance_card_application_id','reversal_operation_id','reversed_at',
      'financial_owner_id','advance_source_type']) is distinct from to_jsonb(b)
    or f.source_type is distinct from 'legacy'
  ), 'Se conservan destinos anteriores');
select fixture.assert_true((select count(*) = 0 from public.reminder_payment_receipts)
  and (select count(*) = 0 from public.reminder_obligation_applications)
  and (select count(*) = 0 from public.reminder_card_applications)
  and (select count(*) = 0 from public.reminder_financial_operations), 'La migración no reconstruye ni registra movimientos');

\echo 'Flujo heredado bajo el rol autenticado'
set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.assert_true((select count(*) = 1 from public.reminder_shared_payments), 'Propietario A solo lee su aporte anterior');
select fixture.assert_true((select count(*) = 1 from public.reminder_fund_allocations), 'Propietario A solo lee su destino anterior');

-- Mismas columnas que usa el formulario para un pago directo a tarjeta y su destino.
insert into public.reminder_shared_payments (id, owner_id, case_id, participant_id, amount, paid_at, method, route, account_id, card_id, notes)
values (fixture.id(63), fixture.id(1), fixture.id(31), fixture.id(41), 15, '2020-01-14', 'Transferencia', 'direct_card', null, fixture.id(21), '') returning id;
insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, account_id, notes)
values (fixture.id(73), fixture.id(1), fixture.id(31), fixture.id(63), 15, '2020-01-14', 'card', fixture.id(21), null, 'Pago directo a la tarjeta');
update public.reminder_shared_payments set amount = 18, paid_at = '2020-01-15' where id = fixture.id(63);
delete from public.reminder_fund_allocations where payment_id = fixture.id(63) and notes = 'Pago directo a la tarjeta';
insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, notes)
values (fixture.id(73), fixture.id(1), fixture.id(31), fixture.id(63), 18, '2020-01-15', 'card', fixture.id(21), 'Pago directo a la tarjeta');
select fixture.assert_true((select amount = 18 from public.reminder_shared_payments where id = fixture.id(63))
  and (select amount = 18 from public.reminder_fund_allocations where id = fixture.id(73)), 'Pago directo y edición heredados permitidos');
delete from public.reminder_shared_payments where id = fixture.id(63);
select fixture.assert_true(not exists (select 1 from public.reminder_fund_allocations where id = fixture.id(73)), 'El borrado en cascada de un aporte heredado sigue operativo');

insert into public.reminder_shared_payments (id, owner_id, case_id, participant_id, amount, paid_at, route, account_id)
values (fixture.id(64), fixture.id(1), fixture.id(31), fixture.id(42), 8, '2020-01-14', 'account', fixture.id(11));
insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, account_id)
values (fixture.id(74), fixture.id(1), fixture.id(31), fixture.id(64), 4, '2020-01-14', 'savings', fixture.id(11));
update public.reminder_fund_allocations set destination_type = 'other', account_id = null, notes = 'Otro destino' where id = fixture.id(74);
select fixture.assert_true((select source_type = 'legacy' and destination_type = 'other' from public.reminder_fund_allocations where id = fixture.id(74)), 'Destino heredado de cuenta y edición permitidos');
delete from public.reminder_fund_allocations where id = fixture.id(74);
delete from public.reminder_shared_payments where id = fixture.id(64);

-- Creación/edición de caso y compra heredados, seguida de SET NULL y cascadas antiguas.
insert into public.reminder_savings_accounts (id, owner_id, name) values (fixture.id(13), fixture.id(1), 'Cuenta temporal');
insert into public.reminder_credit_cards (id, owner_id, name, cut_day, due_day) values (fixture.id(23), fixture.id(1), 'Tarjeta temporal', 10, 20);
insert into public.reminder_shared_cases (id, owner_id, title) values (fixture.id(34), fixture.id(1), 'Caso temporal');
insert into public.reminder_case_participants (id, owner_id, case_id, name) values
  (fixture.id(45), fixture.id(1), fixture.id(34), 'Persona temporal'),
  (fixture.id(46), fixture.id(1), fixture.id(34), 'Otra persona temporal');
insert into public.reminder_shared_purchases
  (id, owner_id, case_id, card_id, description, purchase_date, amount, first_opportunity, second_opportunity, first_installment_date)
values (fixture.id(54), fixture.id(1), fixture.id(34), fixture.id(23), 'Compra temporal', '2020-01-01', 40, '2020-01-15', '2020-02-15', '2020-01-15');
insert into public.reminder_purchase_shares (owner_id, purchase_id, participant_id, amount) values
  (fixture.id(1), fixture.id(54), fixture.id(45), 20), (fixture.id(1), fixture.id(54), fixture.id(46), 20);
update public.reminder_shared_purchases set amount = 50 where id = fixture.id(54);
update public.reminder_purchase_shares set amount = 25 where purchase_id = fixture.id(54);
select fixture.assert_true((select sum(amount) = 50 from public.reminder_purchase_shares where purchase_id = fixture.id(54)), 'Creación y edición de compra con responsabilidades heredadas');
insert into public.reminder_shared_payments (id, owner_id, case_id, participant_id, amount, paid_at, account_id)
values (fixture.id(65), fixture.id(1), fixture.id(34), fixture.id(45), 25, '2020-01-14', fixture.id(13));
insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id)
values (fixture.id(75), fixture.id(1), fixture.id(34), fixture.id(65), 5, '2020-01-14', 'card', fixture.id(23));
delete from public.reminder_savings_accounts where id = fixture.id(13);
delete from public.reminder_credit_cards where id = fixture.id(23);
select fixture.assert_true((select account_id is null from public.reminder_shared_payments where id = fixture.id(65))
  and (select card_id is null from public.reminder_shared_purchases where id = fixture.id(54))
  and (select card_id is null from public.reminder_fund_allocations where id = fixture.id(75)), 'SET NULL de catálogos heredados sigue operativo');
delete from public.reminder_shared_cases where id = fixture.id(34);
select fixture.assert_true(not exists (select 1 from public.reminder_shared_purchases where id = fixture.id(54))
  and not exists (select 1 from public.reminder_case_participants where id = fixture.id(45))
  and not exists (select 1 from public.reminder_purchase_shares where purchase_id = fixture.id(54))
  and not exists (select 1 from public.reminder_shared_payments where id = fixture.id(65))
  and not exists (select 1 from public.reminder_fund_allocations where id = fixture.id(75)), 'Cascadas del caso puramente heredado siguen operativas');
select fixture.expect_error('Cliente A no puede insertar aporte como B', '42501', $$
  insert into public.reminder_shared_payments (owner_id, case_id, participant_id, amount, paid_at)
  values (fixture.id(2), fixture.id(33), fixture.id(44), 5, '2020-01-14')
$$);
reset role;

\echo 'Preparación privilegiada de movimientos ficticios válidos'
insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash, notes) values
  (fixture.id(1), fixture.id(101), 'receipt', 'fixture-receipt-a', ''),
  (fixture.id(1), fixture.id(103), 'advance', 'fixture-advance-a', ''),
  (fixture.id(1), fixture.id(104), 'card_payment', 'fixture-card-a', ''),
  (fixture.id(1), fixture.id(105), 'reversal', 'fixture-reversal-a', 'Reversión ficticia'),
  (fixture.id(2), fixture.id(101), 'receipt', 'fixture-receipt-b', ''),
  (fixture.id(2), fixture.id(104), 'card_payment', 'fixture-card-b', '');
select fixture.assert_true((select count(*) = 2 from public.reminder_financial_operations where id = fixture.id(101)), 'La misma clave de operación se admite para distintos propietarios');
select fixture.expect_error('Clave repetida por el mismo propietario', '23505', $$
  insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash)
  values (fixture.id(1), fixture.id(101), 'receipt', 'duplicada')
$$);

insert into public.reminder_payment_receipts (id, owner_id, operation_id, payer_name, account_id, amount, received_at) values
  (fixture.id(201), fixture.id(1), fixture.id(101), 'Depositante ficticio A', fixture.id(11), 100, '2020-01-15'),
  (fixture.id(202), fixture.id(2), fixture.id(101), 'Depositante ficticio B', fixture.id(12), 60, '2020-01-15');
select fixture.assert_true((select count(*) = 2 from public.reminder_payment_receipts), 'Recepciones propias válidas');
select fixture.expect_error('Cuenta de otro propietario', '23503', $$
  update public.reminder_payment_receipts set account_id = fixture.id(12) where id = fixture.id(201)
$$);
select fixture.expect_error('Recepción con fracción de centavo', '23514', $$
  update public.reminder_payment_receipts set amount = 10.001 where id = fixture.id(201)
$$);
select fixture.expect_error('Recepción con monto cero', '23514', $$
  update public.reminder_payment_receipts set amount = 0 where id = fixture.id(201)
$$);

insert into public.reminder_shared_payments (id, owner_id, case_id, participant_id, amount, paid_at, account_id, receipt_id, operation_id) values
  (fixture.id(81), fixture.id(1), fixture.id(31), fixture.id(41), 60, '2020-01-15', fixture.id(11), fixture.id(201), fixture.id(101)),
  (fixture.id(82), fixture.id(2), fixture.id(33), fixture.id(44), 30, '2020-01-15', fixture.id(12), fixture.id(202), fixture.id(101));
select fixture.expect_error('Aporte gestionado con participante de otro caso', '23503', $$
  update public.reminder_shared_payments set participant_id = fixture.id(43) where id = fixture.id(81)
$$);
select fixture.expect_error('Aporte gestionado con recepción de otro propietario', '23503', $$
  update public.reminder_shared_payments set receipt_id = fixture.id(202) where id = fixture.id(81)
$$);

insert into public.reminder_obligation_applications (id, owner_id, case_id, payment_id, purchase_id, participant_id, installment_number, amount, operation_id, origin) values
  (fixture.id(211), fixture.id(1), fixture.id(31), fixture.id(81), fixture.id(51), fixture.id(41), 1, 30, fixture.id(101), 'confirmed'),
  (fixture.id(212), fixture.id(1), fixture.id(31), fixture.id(81), fixture.id(51), fixture.id(41), 2, 30, fixture.id(101), 'confirmed'),
  (fixture.id(213), fixture.id(2), fixture.id(33), fixture.id(82), fixture.id(53), fixture.id(44), 1, 30, fixture.id(101), 'confirmed');
select fixture.assert_true((select count(*) = 3 from public.reminder_obligation_applications), 'Aplicaciones válidas por compra, cuota y participante');
select fixture.expect_error('Compra de otro propietario', '23503', $$
  update public.reminder_obligation_applications set purchase_id = fixture.id(53) where id = fixture.id(211)
$$);
select fixture.expect_error('Compra de otro caso del mismo propietario', '23503', $$
  update public.reminder_obligation_applications set purchase_id = fixture.id(52) where id = fixture.id(211)
$$);
select fixture.expect_error('Participante del mismo caso que no corresponde al aporte', '23503', $$
  update public.reminder_obligation_applications set participant_id = fixture.id(42) where id = fixture.id(211)
$$);
select fixture.expect_error('Número de cuota no positivo', '23514', $$
  update public.reminder_obligation_applications set installment_number = 0 where id = fixture.id(211)
$$);

insert into public.reminder_fund_allocations (id, owner_id, case_id, amount, allocated_at, destination_type, card_id, source_type, operation_id, purchase_id, participant_id, installment_number) values
  (fixture.id(301), fixture.id(1), fixture.id(31), 5, '2020-01-10', 'card', fixture.id(21), 'owner_advance', fixture.id(103), fixture.id(51), fixture.id(41), 1),
  (fixture.id(302), fixture.id(1), fixture.id(31), 10, '2020-01-10', 'card', fixture.id(21), 'owner_advance', fixture.id(103), fixture.id(51), fixture.id(41), 2);
insert into public.reminder_card_applications (id, owner_id, case_id, fund_allocation_id, purchase_id, participant_id, installment_number, card_id, amount, operation_id, origin, source_type) values
  (fixture.id(401), fixture.id(1), fixture.id(31), fixture.id(301), fixture.id(51), fixture.id(41), 1, fixture.id(21), 5, fixture.id(103), 'confirmed', 'owner_advance'),
  (fixture.id(402), fixture.id(1), fixture.id(31), fixture.id(302), fixture.id(51), fixture.id(41), 2, fixture.id(21), 10, fixture.id(103), 'confirmed', 'owner_advance');

insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, source_type, operation_id, purchase_id, participant_id, installment_number, obligation_application_id, advance_card_application_id)
values (fixture.id(303), fixture.id(1), fixture.id(31), fixture.id(81), 10, '2020-01-15', 'recovery', 'payment', fixture.id(101), fixture.id(51), fixture.id(41), 2, fixture.id(212), fixture.id(402));
select fixture.assert_true((select advance_card_application_id = fixture.id(402) and card_id is null from public.reminder_fund_allocations where id = fixture.id(303)), 'Recuperación válida vinculada al adelanto sin otro abono a TC');
select fixture.expect_error('Recuperación vinculada al adelanto de otra cuota', '23503', $$
  update public.reminder_fund_allocations set advance_card_application_id = fixture.id(401) where id = fixture.id(303)
$$);

insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, source_type, operation_id, purchase_id, participant_id, installment_number, obligation_application_id) values
  (fixture.id(304), fixture.id(1), fixture.id(31), fixture.id(81), 15, '2020-01-16', 'card', fixture.id(21), 'payment', fixture.id(104), fixture.id(51), fixture.id(41), 1, fixture.id(211)),
  (fixture.id(305), fixture.id(2), fixture.id(33), fixture.id(82), 10, '2020-01-16', 'card', fixture.id(22), 'payment', fixture.id(104), fixture.id(53), fixture.id(44), 1, fixture.id(213));
insert into public.reminder_card_applications (id, owner_id, case_id, fund_allocation_id, payment_id, purchase_id, participant_id, installment_number, card_id, amount, operation_id, origin, source_type) values
  (fixture.id(404), fixture.id(1), fixture.id(31), fixture.id(304), fixture.id(81), fixture.id(51), fixture.id(41), 1, fixture.id(21), 15, fixture.id(104), 'confirmed', 'payment'),
  (fixture.id(405), fixture.id(2), fixture.id(33), fixture.id(305), fixture.id(82), fixture.id(53), fixture.id(44), 1, fixture.id(22), 10, fixture.id(104), 'confirmed', 'payment');
select fixture.expect_error('Recuperación vinculada a un abono de otro origen en lugar de adelanto', '23503', $$
  update public.reminder_fund_allocations set advance_card_application_id = fixture.id(404), installment_number = 1,
    obligation_application_id = fixture.id(211) where id = fixture.id(303)
$$);
select fixture.expect_error('Cobertura a otra tarjeta', '23503', $$
  update public.reminder_card_applications set card_id = fixture.id(22) where id = fixture.id(404)
$$);
select fixture.expect_error('Cobertura de tarjeta en otra cuota del movimiento', '23503', $$
  update public.reminder_card_applications set installment_number = 2 where id = fixture.id(404)
$$);
select fixture.expect_error('Vincular abono real a una asignación de otra cuota', '23503', $$
  update public.reminder_fund_allocations set obligation_application_id = fixture.id(212) where id = fixture.id(304)
$$);

\echo 'Protección de historial y forma de reversión (sin reglas de RPC)'
select fixture.expect_error('Borrar una recepción con aportes vinculados', '23503', $$
  delete from public.reminder_payment_receipts where id = fixture.id(201)
$$);
select fixture.expect_error('Borrar aporte financiero protegido', '23503', $$
  delete from public.reminder_shared_payments where id = fixture.id(81)
$$);
select fixture.expect_error('Borrar destino financiero protegido', '23503', $$
  delete from public.reminder_fund_allocations where id = fixture.id(303)
$$);
select fixture.expect_error('Borrar compra con aplicaciones', '23503', $$
  delete from public.reminder_shared_purchases where id = fixture.id(51)
$$);
select fixture.expect_error('Borrar caso en cascada con movimientos nuevos', '23503', $$
  delete from public.reminder_shared_cases where id = fixture.id(31)
$$);
select fixture.expect_error('Reversión con fecha pero sin operación', '23514', $$
  update public.reminder_obligation_applications set reversed_at = now() where id = fixture.id(211)
$$);
select fixture.expect_error('El esquema no permite marcar un abono real como recuperación revertida', '23514', $$
  update public.reminder_fund_allocations set reversal_operation_id = fixture.id(105), reversed_at = now() where id = fixture.id(304)
$$);
-- Ejercicio de representabilidad, no autorización de negocio: se revoca una recuperación
-- en la misma transacción que su asignación. Las dependencias de cuotas son trabajo de las RPC.
begin;
update public.reminder_fund_allocations set reversal_operation_id = fixture.id(105), reversed_at = now() where id = fixture.id(303);
update public.reminder_obligation_applications set reversal_operation_id = fixture.id(105), reversed_at = now() where id = fixture.id(212);
commit;
select fixture.assert_true((select reversal_operation_id = fixture.id(105) from public.reminder_fund_allocations where id = fixture.id(303))
  and (select reversal_operation_id = fixture.id(105) from public.reminder_obligation_applications where id = fixture.id(212))
  and (select amount = 10 and reversal_operation_id is null from public.reminder_fund_allocations where id = fixture.id(302)), 'Reversión representable conservando recuperación, asignación y adelanto original');

\echo 'RLS y permisos de las estructuras financieras nuevas'
set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
do $$
declare
  name text;
  owner_id uuid := fixture.id(1);
  own_count integer;
  foreign_count integer;
begin
  foreach name in array array['reminder_financial_operations', 'reminder_payment_receipts', 'reminder_obligation_applications', 'reminder_card_applications'] loop
    execute format('select count(*) filter (where owner_id = $1), count(*) filter (where owner_id <> $1) from public.%I', name)
      into own_count, foreign_count using owner_id;
    perform fixture.assert_true(own_count > 0 and foreign_count = 0, 'A solo lee sus filas de ' || name);
    perform fixture.expect_error('INSERT directo rechazado en ' || name, '42501', format('insert into public.%I default values', name));
    perform fixture.expect_error('UPDATE directo rechazado en ' || name, '42501', format('update public.%I set owner_id = owner_id', name));
    perform fixture.expect_error('DELETE directo rechazado en ' || name, '42501', format('delete from public.%I', name));
  end loop;
end $$;

select fixture.expect_error('Cliente no puede asignar operation_id a un aporte', '42501', $$
  update public.reminder_shared_payments set operation_id = fixture.id(101) where id = fixture.id(61)
$$);
select fixture.expect_error('Cliente no puede cambiar los metadatos financieros de un destino', '42501', $$
  update public.reminder_fund_allocations set source_type = 'owner_advance' where id = fixture.id(71)
$$);
select fixture.expect_error('Cliente no puede usar un aporte gestionado como fuente de un destino heredado', '42501', $$
  insert into public.reminder_fund_allocations (owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id)
  values (fixture.id(1), fixture.id(31), fixture.id(81), 1, '2020-01-16', 'card', fixture.id(21))
$$);
update public.reminder_shared_payments set amount = 99 where id = fixture.id(81);
delete from public.reminder_shared_payments where id = fixture.id(81);
update public.reminder_fund_allocations set amount = 99 where id = fixture.id(304);
delete from public.reminder_fund_allocations where id = fixture.id(304);
select fixture.assert_true((select amount = 60 from public.reminder_shared_payments where id = fixture.id(81))
  and (select amount = 15 from public.reminder_fund_allocations where id = fixture.id(304)), 'UPDATE y DELETE por columnas antiguas no alteran filas gestionadas');

select set_config('request.jwt.claim.sub', fixture.id(2)::text, false);
do $$
declare
  name text;
  owner_id uuid := fixture.id(2);
  own_count integer;
  foreign_count integer;
begin
  foreach name in array array['reminder_financial_operations', 'reminder_payment_receipts', 'reminder_obligation_applications', 'reminder_card_applications'] loop
    execute format('select count(*) filter (where owner_id = $1), count(*) filter (where owner_id <> $1) from public.%I', name)
      into own_count, foreign_count using owner_id;
    perform fixture.assert_true(own_count > 0 and foreign_count = 0, 'B solo lee sus filas de ' || name);
  end loop;
end $$;
select fixture.assert_true((select count(*) = 2 from public.reminder_shared_payments), 'B solo lee sus aportes heredados y gestionados');
reset role;

\echo 'Todas las comprobaciones SQL terminaron correctamente.'
