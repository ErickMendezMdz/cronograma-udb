\set ON_ERROR_STOP on
begin;
-- Cierre previo del esquema legado. Mantiene las lecturas; los escritores
-- privilegiados y las solicitudes en vuelo deben pausarse por separado.
do $$
declare t record; f record; cols text;
begin
 for t in select oid,relname from pg_class where relnamespace='public'::regnamespace and relkind='r' and relname like 'reminder\_%' escape '\' loop
  execute format('revoke insert,update,delete,truncate on public.%I from public,anon,authenticated',t.relname);
  select string_agg(quote_ident(attname),',') into cols from pg_attribute where attrelid=t.oid and attnum>0 and not attisdropped;
  execute format('revoke insert (%s), update (%s) on public.%I from public,anon,authenticated',cols,cols,t.relname);
 end loop;
 for f in select oid::regprocedure as signature from pg_proc where pronamespace='public'::regnamespace and proname in (
    'reminder_create_payment','reminder_update_payment','reminder_delete_payment','reminder_create_allocation','reminder_update_allocation',
    'reminder_delete_allocation','reminder_confirm_receipt','reminder_confirm_distribution','reminder_pay_card','reminder_reverse_application',
    'reminder_direct_participant_payment','reminder_manage_setup') loop
  execute format('revoke execute on function %s from public,anon,authenticated', f.signature);
 end loop;
end $$;
\ir recordatorios_verificar_pausa.sql
commit;
