\set ON_ERROR_STOP on
do $$
begin
  if current_database() <> 'recordatorios_validation' or current_user <> 'fixture_admin'
    or inet_server_addr() is not null or current_setting('listen_addresses') <> ''
    or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then
    raise exception 'Se requiere la base descartable de Recordatorios.';
  end if;
end $$;

\ir ../recordatorios_crear_aporte.sql

-- Adaptador de datos ficticios, ejecutado con los permisos del invocador.
create function fixture.call_payment(
  operation integer, amount numeric default 10, route text default 'account',
  case_number integer default 32, participant integer default 43,
  account integer default 11, card integer default null, owner_number integer default 1
) returns jsonb language sql as $$
  select public.reminder_create_payment(fixture.id(owner_number), fixture.id(operation),
    fixture.id(case_number), fixture.id(participant), amount, '2020-03-15', 'Transferencia',
    route, fixture.id(account), fixture.id(card), 'Aporte ficticio ' || operation::text)
$$;

select fixture.assert_true(not has_function_privilege('anon', 'public.reminder_create_payment(uuid,uuid,uuid,uuid,numeric,date,text,text,uuid,uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.reminder_create_payment(uuid,uuid,uuid,uuid,numeric,date,text,text,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.reminder_lock_owner(uuid)', 'EXECUTE'), 'RPC disponible solo para autenticados; bloqueo interno protegido');

set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.call_payment(2101, 23.45);
select fixture.assert_true((select count(*) = 1 from public.reminder_shared_payments where notes = 'Aporte ficticio 2101' and amount = 23.45 and account_id = fixture.id(11) and operation_id is null)
  and (select result->>'allocation_id' is null from public.reminder_financial_operations where id = fixture.id(2101))
  and not exists (select 1 from public.reminder_fund_allocations where payment_id = (select (result->>'payment_id')::uuid from public.reminder_financial_operations where id = fixture.id(2101))), 'Aporte en cuenta sin destino a tarjeta');

select fixture.call_payment(2102, 12.34, 'direct_card', 32, 43, null, 21);
select fixture.assert_true((select count(*) = 1 from public.reminder_shared_payments where notes = 'Aporte ficticio 2102' and amount = 12.34 and route = 'direct_card' and card_id = fixture.id(21))
  and (select count(*) = 1 from public.reminder_fund_allocations where id = (select (result->>'allocation_id')::uuid from public.reminder_financial_operations where id = fixture.id(2102))
    and payment_id = (select (result->>'payment_id')::uuid from public.reminder_financial_operations where id = fixture.id(2102))
    and amount = 12.34 and card_id = fixture.id(21) and destination_type = 'card' and source_type = 'legacy' and notes = 'Pago directo a la tarjeta'), 'Pago directo a TC y destino confirmado');
select fixture.assert_true(fixture.call_payment(2102, 12.340, 'direct_card', 32, 43, null, 21) = (select result from public.reminder_financial_operations where id = fixture.id(2102))
  and (select count(*) = 1 from public.reminder_shared_payments where notes = 'Aporte ficticio 2102'), 'Reintento devuelve resultado original sin duplicar, normalizando centavos');
select fixture.expect_error('Misma clave con importe distinto', '22023', $$ select fixture.call_payment(2102, 12.35, 'direct_card', 32, 43, null, 21) $$);

-- Permisos de transición: la RPC crea filas heredadas, utilizables por el formulario actual.
update public.reminder_shared_payments set notes = 'Aporte ficticio 2101 editado' where id = (select (result->>'payment_id')::uuid from public.reminder_financial_operations where id = fixture.id(2101));
insert into public.reminder_fund_allocations (owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id)
select fixture.id(1), fixture.id(32), (result->>'payment_id')::uuid, 5, '2020-03-15', 'card', fixture.id(21)
from public.reminder_financial_operations where id = fixture.id(2101);
select fixture.assert_true((select count(*) = 1 from public.reminder_shared_payments where notes = 'Aporte ficticio 2101 editado')
  and (select count(*) = 1 from public.reminder_fund_allocations where payment_id = (select (result->>'payment_id')::uuid from public.reminder_financial_operations where id = fixture.id(2101))), 'Edición y destino heredados sobre un aporte creado por RPC');
delete from public.reminder_shared_payments where id = (select (result->>'payment_id')::uuid from public.reminder_financial_operations where id = fixture.id(2101));
select fixture.assert_true(not exists (select 1 from public.reminder_shared_payments where notes = 'Aporte ficticio 2101 editado')
  and fixture.call_payment(2101, 23.45) = (select result from public.reminder_financial_operations where id = fixture.id(2101)), 'Eliminación heredada permitida; el reintento conserva la confirmación original');

select fixture.expect_error('Propietario declarado ajeno a la sesión', '42501', $$ select fixture.call_payment(2110, 10, 'account', 33, 44, 12, null, 2) $$);
select fixture.expect_error('Caso de otro propietario', '42501', $$ select fixture.call_payment(2111, 10, 'account', 33, 44, 11) $$);
select fixture.expect_error('Participante de otro caso propio', '42501', $$ select fixture.call_payment(2112, 10, 'account', 32, 41, 11) $$);
select fixture.expect_error('Participante de otro propietario', '42501', $$ select fixture.call_payment(2113, 10, 'account', 32, 44, 11) $$);
select fixture.expect_error('Cuenta de otro propietario', '42501', $$ select fixture.call_payment(2114, 10, 'account', 32, 43, 12) $$);
select fixture.expect_error('Tarjeta de otro propietario', '42501', $$ select fixture.call_payment(2115, 10, 'direct_card', 32, 43, null, 22) $$);
select fixture.expect_error('Fracción de centavo', '22023', $$ select fixture.call_payment(2116, 10.001) $$);
select fixture.expect_error('Importe cero', '22023', $$ select fixture.call_payment(2117, 0) $$);
select fixture.expect_error('Importe no finito', '22023', $$ select fixture.call_payment(2118, 'NaN'::numeric) $$);
select fixture.expect_error('Cuenta requerida en tasa cero', '22023', $$ select fixture.call_payment(2119, 10, 'account', 32, 43, null) $$);
select fixture.expect_error('Pago directo sin tarjeta', '22023', $$ select fixture.call_payment(2120, 10, 'direct_card', 32, 43, null) $$);
select fixture.expect_error('Ruta con referencias incompatibles', '22023', $$ select fixture.call_payment(2121, 10, 'account', 32, 43, 11, 21) $$);
select set_config('request.jwt.claim.sub', '', false);
select fixture.expect_error('Sesión sin identidad', '42501', $$ select fixture.call_payment(2122) $$);

select set_config('request.jwt.claim.sub', fixture.id(2)::text, false);
select fixture.call_payment(2101, 5, 'account', 1004, 1105, null, null, 2);
select fixture.assert_true((select count(*) = 1 from public.reminder_shared_payments where notes = 'Aporte ficticio 2101' and account_id is null and amount = 5)
  and (select count(*) = 1 from public.reminder_financial_operations where id = fixture.id(2101)), 'Compra compartida sin cuenta y clave reutilizada por otro propietario');
reset role;

-- Fallo deliberado después del INSERT del aporte. El trigger solo existe en la fixture.
create function fixture.fail_direct_destination() returns trigger language plpgsql as $$
begin
  if new.amount = 13.37 and new.notes = 'Pago directo a la tarjeta' then
    raise exception 'Fallo ficticio después de insertar el aporte' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger fixture_fail_direct_destination before insert on public.reminder_fund_allocations
  for each row execute function fixture.fail_direct_destination();

set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.expect_error('Fallo después de insertar aporte', 'P0001', $$ select fixture.call_payment(2130, 13.37, 'direct_card', 32, 43, null, 21) $$);
select fixture.assert_true(not exists (select 1 from public.reminder_shared_payments where notes = 'Aporte ficticio 2130')
  and not exists (select 1 from public.reminder_fund_allocations where amount = 13.37 and notes = 'Pago directo a la tarjeta')
  and not exists (select 1 from public.reminder_financial_operations where id = fixture.id(2130)), 'Fallo intermedio revierte aporte, destino y registro de operación');
reset role;
drop trigger fixture_fail_direct_destination on public.reminder_fund_allocations;
drop function fixture.fail_direct_destination();
set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.call_payment(2130, 13.37, 'direct_card', 32, 43, null, 21);
select fixture.assert_true((select count(*) = 1 from public.reminder_shared_payments where notes = 'Aporte ficticio 2130')
  and (select count(*) = 1 from public.reminder_financial_operations where id = fixture.id(2130)), 'La misma clave puede confirmarse tras un rollback');
reset role;
