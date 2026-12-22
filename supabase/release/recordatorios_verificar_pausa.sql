\set ON_ERROR_STOP on
-- Si hay un permiso de escritura directo o una RPC mutante accesible, falla.
do $$
declare role_name text; t record; f record;
begin
 for role_name in select unnest(array['anon','authenticated']) loop
  for t in select oid,relname from pg_class where relnamespace='public'::regnamespace and relkind='r' and relname like 'reminder\_%' escape '\' loop
   if has_table_privilege(role_name,t.oid,'INSERT,UPDATE,DELETE,TRUNCATE')
      or has_any_column_privilege(role_name,t.oid,'INSERT,UPDATE') then
    raise exception 'Escritura directa aún permitida: % %',role_name,t.relname;
   end if;
  end loop;
  for f in select oid,proname from pg_proc where pronamespace='public'::regnamespace and proname in (
    'reminder_create_payment','reminder_update_payment','reminder_delete_payment','reminder_create_allocation','reminder_update_allocation',
    'reminder_delete_allocation','reminder_confirm_receipt','reminder_confirm_distribution','reminder_pay_card','reminder_reverse_application',
    'reminder_direct_participant_payment','reminder_manage_setup') loop
   if has_function_privilege(role_name,f.oid,'EXECUTE') then raise exception 'RPC aún permitida: % %',role_name,f.proname; end if;
  end loop;
 end loop;
end $$;
