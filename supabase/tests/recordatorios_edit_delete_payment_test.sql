\set ON_ERROR_STOP on
do $$
begin
  if current_database() <> 'recordatorios_validation' or current_user <> 'fixture_admin'
    or inet_server_addr() is not null or current_setting('listen_addresses') <> ''
    or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then
    raise exception 'Se requiere la base descartable de Recordatorios.';
  end if;
end $$;

\ir ../recordatorios_editar_eliminar_aporte.sql

create function fixture.created_payment(operation integer, owner_number integer default 1)
returns uuid language sql as $$
  select (result->>'payment_id')::uuid from public.reminder_financial_operations
    where owner_id = fixture.id(owner_number) and id = fixture.id(operation)
$$;
create function fixture.edit_payment(operation integer, payment uuid, amount numeric default 20,
  route text default 'account', case_number integer default 32, participant integer default 43,
  account integer default 11, card integer default null, owner_number integer default 1)
returns jsonb language sql as $$
  select public.reminder_update_payment(fixture.id(owner_number), fixture.id(operation), payment,
    fixture.id(case_number), fixture.id(participant), amount, '2020-03-16', 'Efectivo',
    route, fixture.id(account), fixture.id(card), 'Corrección ficticia')
$$;
create function fixture.remove_payment(operation integer, payment uuid, owner_number integer default 1)
returns jsonb language sql as $$
  select public.reminder_delete_payment(fixture.id(owner_number), fixture.id(operation), payment)
$$;
select fixture.assert_true(not has_function_privilege('anon', 'public.reminder_update_payment(uuid,uuid,uuid,uuid,uuid,numeric,date,text,text,uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reminder_delete_payment(uuid,uuid,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.reminder_update_payment(uuid,uuid,uuid,uuid,uuid,numeric,date,text,text,uuid,uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.reminder_delete_payment(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.reminder_lock_legacy_payment(uuid,uuid)', 'EXECUTE'), 'RPC de corrección solo para autenticados');

set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.call_payment(2301, 100);
insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id)
values (fixture.id(2401), fixture.id(1), fixture.id(32), fixture.created_payment(2301), 40, '2020-03-15', 'card', fixture.id(21));
select fixture.edit_payment(2302, fixture.created_payment(2301), 60);
select fixture.assert_true((select amount = 60 and method = 'Efectivo' from public.reminder_shared_payments where id = fixture.created_payment(2301))
  and (select amount = 40 from public.reminder_fund_allocations where id = fixture.id(2401)), 'Edición en cuenta conserva el destino independiente');
select fixture.expect_error('Reducción por debajo de lo destinado', '22023', $$ select fixture.edit_payment(2303, fixture.created_payment(2301), 39.99) $$);
select fixture.expect_error('Cambio a pago directo con destino independiente', '22023', $$ select fixture.edit_payment(2304, fixture.created_payment(2301), 60, 'direct_card', 32, 43, null, 21) $$);
select fixture.expect_error('Edición con participante de otro caso', '42501', $$ select fixture.edit_payment(2305, fixture.created_payment(2301), 60, 'account', 32, 41) $$);
select fixture.expect_error('Edición con cuenta ajena', '42501', $$ select fixture.edit_payment(2306, fixture.created_payment(2301), 60, 'account', 32, 43, 12) $$);
select fixture.expect_error('Edición con tarjeta ajena', '42501', $$ select fixture.edit_payment(2307, fixture.created_payment(2301), 60, 'direct_card', 32, 43, null, 22) $$);
select fixture.expect_error('Edición con fracción de centavo', '22023', $$ select fixture.edit_payment(2308, fixture.created_payment(2301), 60.001) $$);
select fixture.expect_error('Edición de aporte ajeno', '42501', $$ select fixture.edit_payment(2309, fixture.id(62)) $$);
select fixture.expect_error('Eliminación de aporte ajeno', '42501', $$ select fixture.remove_payment(2310, fixture.id(62)) $$);
select fixture.expect_error('Identidad ajena al eliminar', '42501', $$ select fixture.remove_payment(2311, fixture.id(62), 2) $$);
select fixture.expect_error('Edición de aporte protegido por recepción y recuperación', '23503', $$ select fixture.edit_payment(2312, fixture.id(81), 60, 'account', 31, 41) $$);
select fixture.expect_error('Eliminación de aporte protegido', '23503', $$ select fixture.remove_payment(2313, fixture.id(81)) $$);
select fixture.expect_error('Edición de cobertura histórica', '23503', $$ select fixture.edit_payment(2314, fixture.id(1301), 60, 'account', 1001, 1101) $$);
select fixture.expect_error('Eliminación de cobertura histórica', '23503', $$ select fixture.remove_payment(2315, fixture.id(1301)) $$);
select fixture.assert_true(fixture.edit_payment(2302, fixture.created_payment(2301), 60.00) = (select result from public.reminder_financial_operations where id = fixture.id(2302)), 'Reintento de edición devuelve resultado original');
select fixture.expect_error('Conflicto de importe con clave de edición', '22023', $$ select fixture.edit_payment(2302, fixture.created_payment(2301), 61) $$);
select fixture.expect_error('Conflicto entre edición y eliminación', '22023', $$ select fixture.remove_payment(2302, fixture.created_payment(2301)) $$);
select fixture.assert_true((select amount = 60 from public.reminder_shared_payments where id = fixture.created_payment(2301))
  and (select amount = 40 from public.reminder_fund_allocations where id = fixture.id(2401))
  and not exists (select 1 from public.reminder_financial_operations where id between fixture.id(2303) and fixture.id(2315)), 'Rechazos conservan aporte, destino y registro de operaciones');

select fixture.call_payment(2320, 12, 'direct_card', 32, 43, null, 21);
select fixture.edit_payment(2321, fixture.created_payment(2320), 15, 'direct_card', 32, 43, null, 21);
select fixture.assert_true((select amount = 15 from public.reminder_shared_payments where id = fixture.created_payment(2320))
  and (select count(*) = 1 and sum(amount) = 15 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2320)), 'Edición directa sustituye destino automático');
select fixture.edit_payment(2322, fixture.created_payment(2320), 10);
select fixture.assert_true(not exists (select 1 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2320)), 'Corrección de ruta directa a cuenta elimina destino automático');
select fixture.edit_payment(2323, fixture.created_payment(2320), 11, 'direct_card', 32, 43, null, 21);
select fixture.assert_true((select count(*) = 1 and sum(amount) = 11 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2320)), 'Corrección de cuenta a tarjeta crea destino automático');
reset role;

-- Guardar fotografías completas antes de provocar fallos tras modificar las filas.
create table fixture.edit_before as select * from public.reminder_shared_payments where id = fixture.created_payment(2320);
create table fixture.funds_before as select * from public.reminder_fund_allocations where payment_id = fixture.created_payment(2320);
grant select on fixture.edit_before, fixture.funds_before to authenticated;
create function fixture.fail_correction() returns trigger language plpgsql as $$
begin
  if new.id in (fixture.id(2324), fixture.id(2325)) then
    raise exception 'Fallo ficticio al registrar operación de corrección' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger fixture_fail_correction before insert on public.reminder_financial_operations
  for each row execute function fixture.fail_correction();

set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.expect_error('Fallo después de editar aporte y destino', 'P0001', $$ select fixture.edit_payment(2324, fixture.created_payment(2320), 25, 'direct_card', 32, 43, null, 21) $$);
select fixture.expect_error('Fallo después de eliminar aporte y destino', 'P0001', $$ select fixture.remove_payment(2325, fixture.created_payment(2320)) $$);
select fixture.assert_true((select to_jsonb(p) from public.reminder_shared_payments p where id = fixture.created_payment(2320)) = (select to_jsonb(p) from fixture.edit_before p)
  and (select jsonb_agg(to_jsonb(f) order by id) from public.reminder_fund_allocations f where payment_id = fixture.created_payment(2320)) = (select jsonb_agg(to_jsonb(f) order by id) from fixture.funds_before f)
  and not exists(select 1 from public.reminder_financial_operations where id in (fixture.id(2324), fixture.id(2325))), 'Rollback conserva íntegramente aporte y destinos');
reset role;
drop trigger fixture_fail_correction on public.reminder_financial_operations;

set role authenticated;
select set_config('request.jwt.claim.sub', fixture.id(1)::text, false);
select fixture.edit_payment(2324, fixture.created_payment(2320), 25, 'direct_card', 32, 43, null, 21);
select fixture.remove_payment(2325, fixture.created_payment(2320));
select fixture.assert_true(not exists(select 1 from public.reminder_shared_payments where id = fixture.created_payment(2320))
  and not exists(select 1 from public.reminder_fund_allocations where payment_id = fixture.created_payment(2320))
  and fixture.remove_payment(2325, fixture.created_payment(2320)) = (select result from public.reminder_financial_operations where id = fixture.id(2325)), 'Reintento tras rollback y eliminación idempotente con cascada');
select fixture.assert_true(fixture.edit_payment(2324, fixture.created_payment(2320), 25, 'direct_card', 32, 43, null, 21) = (select result from public.reminder_financial_operations where id = fixture.id(2324)), 'Reintento de edición anterior a eliminación conserva resultado sin recrear aporte');
select fixture.expect_error('Clave de eliminación reutilizada con otro aporte', '22023', $$ select fixture.remove_payment(2325, fixture.created_payment(2301)) $$);
select fixture.call_payment(2340, 20, 'direct_card', 32, 43, null, 21);
reset role;
