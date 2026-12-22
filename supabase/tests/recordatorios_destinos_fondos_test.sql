\set ON_ERROR_STOP on
do $$
begin
  if current_database() <> 'recordatorios_validation' or current_user <> 'fixture_admin'
    or inet_server_addr() is not null or current_setting('listen_addresses') <> ''
    or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then
    raise exception 'Se requiere la base descartable de Recordatorios.';
  end if;
end $$;

\ir ../recordatorios_destinos_fondos.sql

create function fixture.create_destination(operation integer, payment uuid, amount numeric,
  case_number integer default 32, kind text default 'card', card integer default 21,
  account integer default null, owner_number integer default 1, notes text default 'Destino ficticio')
returns jsonb language sql as $$
  select public.reminder_create_allocation(fixture.id(owner_number), fixture.id(operation), fixture.id(case_number),
    payment, amount, '2020-03-17', kind, fixture.id(card), fixture.id(account), notes)
$$;
create function fixture.created_destination(operation integer, owner_number integer default 1)
returns uuid language sql as $$
  select (result->>'allocation_id')::uuid from public.reminder_financial_operations
    where owner_id = fixture.id(owner_number) and id = fixture.id(operation)
$$;
create function fixture.edit_destination(operation integer, destination uuid, payment uuid, amount numeric,
  case_number integer default 32, kind text default 'card', card integer default 21,
  account integer default null, owner_number integer default 1)
returns jsonb language sql as $$
  select public.reminder_update_allocation(fixture.id(owner_number), fixture.id(operation), destination,
    fixture.id(case_number), payment, amount, '2020-03-18', kind, fixture.id(card), fixture.id(account), 'Corrección ficticia')
$$;
create function fixture.remove_destination(operation integer, destination uuid, owner_number integer default 1)
returns jsonb language sql as $$
  select public.reminder_delete_allocation(fixture.id(owner_number), fixture.id(operation), destination)
$$;

select fixture.assert_true(not has_function_privilege('anon', 'public.reminder_create_allocation(uuid,uuid,uuid,uuid,numeric,date,text,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reminder_update_allocation(uuid,uuid,uuid,uuid,uuid,numeric,date,text,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reminder_delete_allocation(uuid,uuid,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.reminder_create_allocation(uuid,uuid,uuid,uuid,numeric,date,text,uuid,uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.reminder_update_allocation(uuid,uuid,uuid,uuid,uuid,numeric,date,text,uuid,uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.reminder_delete_allocation(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.reminder_manage_legacy_allocation(text,uuid,uuid,uuid,uuid,uuid,numeric,date,text,uuid,uuid,text)', 'EXECUTE'),
  'RPC de destinos accesibles solo a autenticados; helper privado');

set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.call_payment(2501, 100);
select fixture.create_destination(2502, fixture.created_payment(2501), 40);
select fixture.create_destination(2503, fixture.created_payment(2501), 30);
select fixture.assert_true((select count(*) = 2 and sum(amount) = 70 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2501)), 'Dos destinos válidos conservan el saldo de 30');
select fixture.expect_error('Creación sobre saldo disponible', '22023', $$ select fixture.create_destination(2504, fixture.created_payment(2501), 30.01) $$);
select fixture.edit_destination(2505, fixture.created_destination(2502), fixture.created_payment(2501), 70);
select fixture.assert_true((select count(*) = 2 and sum(amount) = 100 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2501))
  and (select amount = 70 from public.reminder_fund_allocations where id = fixture.created_destination(2502)), 'Edición al límite exacto excluye una sola vez su monto anterior');
select fixture.expect_error('Edición supera saldo en un centavo', '22023', $$ select fixture.edit_destination(2506, fixture.created_destination(2502), fixture.created_payment(2501), 70.01) $$);
select fixture.assert_true(fixture.edit_destination(2505, fixture.created_destination(2502), fixture.created_payment(2501), 70.00) = (select result from public.reminder_financial_operations where id = fixture.id(2505)), 'Reintento de edición conserva resultado sin liberar fondos otra vez');
select fixture.expect_error('Clave de edición con otros datos', '22023', $$ select fixture.edit_destination(2505, fixture.created_destination(2502), fixture.created_payment(2501), 60) $$);
select fixture.expect_error('Clave de aporte reutilizada como destino', '22023', $$ select fixture.create_destination(2501, fixture.created_payment(2501), 1) $$);
select fixture.remove_destination(2507, fixture.created_destination(2503));
select fixture.assert_true(fixture.remove_destination(2507, fixture.created_destination(2503)) = (select result from public.reminder_financial_operations where id = fixture.id(2507))
  and (select sum(amount) = 70 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2501)), 'Eliminación y reintento liberan 30 una sola vez');
select fixture.create_destination(2508, fixture.created_payment(2501), 30);
select fixture.assert_true(fixture.create_destination(2508, fixture.created_payment(2501), 30.00) = (select result from public.reminder_financial_operations where id = fixture.id(2508))
  and (select count(*) = 2 and sum(amount) = 100 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2501)), 'Creación al límite exacto y reintento sin duplicación');
select fixture.expect_error('Clave de eliminación con otro destino', '22023', $$ select fixture.remove_destination(2507, fixture.created_destination(2508)) $$);
select fixture.expect_error('Aporte ajeno', '42501', $$ select fixture.create_destination(2510, fixture.id(62), 1, 33) $$);
select fixture.expect_error('Caso ajeno', '42501', $$ select fixture.create_destination(2511, fixture.created_payment(2501), 1, 33) $$);
select fixture.expect_error('Tarjeta ajena', '42501', $$ select fixture.create_destination(2512, fixture.created_payment(2501), 1, 32, 'card', 22) $$);
select fixture.expect_error('Editar destino ajeno', '42501', $$ select fixture.edit_destination(2513, fixture.id(72), fixture.id(62), 1, 33) $$);
select fixture.expect_error('Eliminar destino ajeno', '42501', $$ select fixture.remove_destination(2514, fixture.id(72)) $$);
select fixture.expect_error('Fracción de centavo', '22023', $$ select fixture.create_destination(2515, fixture.created_payment(2501), 1.001) $$);
select fixture.expect_error('Importe cero', '22023', $$ select fixture.create_destination(2516, fixture.created_payment(2501), 0) $$);
select fixture.expect_error('Identidad ajena', '42501', $$ select fixture.remove_destination(2517, fixture.id(72), 2) $$);
select fixture.expect_error('Ruta incompatible en tasa cero', '22023', $$ select fixture.create_destination(2518, fixture.created_payment(2501), 1, 32, 'other', null) $$);
select fixture.expect_error('Nota automática reservada', '22023', $$ select fixture.create_destination(2519, fixture.created_payment(2501), 1, 32, 'card', 21, null, 1, 'Pago directo a la tarjeta') $$);
select fixture.expect_error('Destino automático protegido', '22023', $$ select fixture.remove_destination(2520, fixture.created_destination(2102)) $$);
select fixture.expect_error('Edición de destino automático protegida', '22023', $$ select fixture.edit_destination(2521, fixture.created_destination(2102), fixture.created_payment(2102), 1) $$);
select fixture.expect_error('Nuevo destino sobre pago directo', '22023', $$ select fixture.create_destination(2522, fixture.created_payment(2102), 1) $$);
select fixture.expect_error('Recuperación revertida protegida', '23503', $$ select fixture.remove_destination(2523, fixture.id(303)) $$);
select fixture.expect_error('Adelanto propio protegido', '23503', $$ select fixture.remove_destination(2524, fixture.id(301)) $$);
select fixture.expect_error('Destino histórico reconstruido protegido', '23503', $$ select fixture.edit_destination(2525, fixture.id(1401), fixture.id(1301), 1, 1001) $$);
select fixture.expect_error('No destinar nuevas sumas de fuente reconstruida sin conciliación', '23503', $$ select fixture.create_destination(2526, fixture.id(1301), 1, 1001) $$);
select fixture.call_payment(2527, 50);
select fixture.expect_error('Edición intenta cambiar aporte de origen', '42501', $$ select fixture.edit_destination(2528, fixture.created_destination(2502), fixture.created_payment(2527), 1) $$);
select fixture.assert_true((select sum(amount) = 100 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2501))
  and not exists (select 1 from public.reminder_financial_operations where id = fixture.id(2528)), 'Rechazos preservan el saldo y la vinculación original');

-- Compras compartidas conserva cuenta, tarjeta y otro.
select set_config('request.jwt.claim.sub', fixture.id(2)::text, false);
select fixture.call_payment(2530, 50, 'account', 1004, 1105, null, null, 2);
select fixture.create_destination(2531, fixture.created_payment(2530,2), 15, 1004, 'savings', null, 12, 2);
select fixture.create_destination(2532, fixture.created_payment(2530,2), 10, 1004, 'other', null, null, 2);
select fixture.create_destination(2533, fixture.created_payment(2530,2), 25, 1004, 'card', 22, null, 2);
select fixture.expect_error('Cuenta destino ajena', '42501', $$ select fixture.create_destination(2534, fixture.created_payment(2530,2), 1, 1004, 'savings', null, 11, 2) $$);
select fixture.assert_true((select count(*) = 3 and sum(amount) = 50 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2530,2)), 'Compartidas conserva los tres destinos al límite exacto');
reset role;

create table fixture.destinations_before as select * from public.reminder_fund_allocations where payment_id = fixture.created_payment(2501);
grant select on fixture.destinations_before to authenticated;
create function fixture.fail_destination_operation() returns trigger language plpgsql as $$
begin
  if new.id in (fixture.id(2541), fixture.id(2542), fixture.id(2543)) then
    raise exception 'Fallo ficticio al registrar destino' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger fixture_fail_destination_operation before insert on public.reminder_financial_operations
  for each row execute function fixture.fail_destination_operation();
set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.expect_error('Fallo después de crear destino', 'P0001', $$ select fixture.create_destination(2541, fixture.created_payment(2527), 20) $$);
select fixture.expect_error('Fallo después de editar destino', 'P0001', $$ select fixture.edit_destination(2542, fixture.created_destination(2502), fixture.created_payment(2501), 60) $$);
select fixture.expect_error('Fallo después de eliminar destino', 'P0001', $$ select fixture.remove_destination(2543, fixture.created_destination(2502)) $$);
select fixture.assert_true((select jsonb_agg(to_jsonb(f) order by id) from public.reminder_fund_allocations f where payment_id = fixture.created_payment(2501)) =
  (select jsonb_agg(to_jsonb(f) order by id) from fixture.destinations_before f)
  and not exists(select 1 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2527))
  and not exists(select 1 from public.reminder_financial_operations where id in (fixture.id(2541),fixture.id(2542),fixture.id(2543))), 'Rollback conserva todos los destinos y el registro de operaciones');
reset role;
drop trigger fixture_fail_destination_operation on public.reminder_financial_operations;
set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.create_destination(2541, fixture.created_payment(2527), 20);
select fixture.edit_destination(2542, fixture.created_destination(2502), fixture.created_payment(2501), 60);
select fixture.remove_destination(2543, fixture.created_destination(2502));
select fixture.assert_true((select sum(amount) = 30 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2501))
  and (select sum(amount) = 20 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2527)), 'Las mismas claves confirman tras rollback');
select fixture.call_payment(2550, 100);
select fixture.call_payment(2560, 100);
select fixture.call_payment(2570, 100);
reset role;

-- Adaptador para comprobar el SQLSTATE de la sesión concurrente y retornar JSON al guion.
create function fixture.expect_destination_conflict(statement text) returns jsonb language plpgsql as $$
begin
  perform fixture.expect_error('Saldo vigente en sesión concurrente', '22023', statement);
  return jsonb_build_object('rejected', true);
end $$;
