\set ON_ERROR_STOP on
begin;
-- Reanudar solo después de verificar la conciliación y el frontend compatible. El cierre directo permanece vigente.
-- No altera RLS ni privilegios de lectura, ni otras funciones del portal.
grant execute on function
 public.reminder_create_payment(uuid,uuid,uuid,uuid,numeric,date,text,text,uuid,uuid,text),
 public.reminder_update_payment(uuid,uuid,uuid,uuid,uuid,numeric,date,text,text,uuid,uuid,text),
 public.reminder_delete_payment(uuid,uuid,uuid),
 public.reminder_create_allocation(uuid,uuid,uuid,uuid,numeric,date,text,uuid,uuid,text),
 public.reminder_update_allocation(uuid,uuid,uuid,uuid,uuid,numeric,date,text,uuid,uuid,text),
 public.reminder_delete_allocation(uuid,uuid,uuid),
 public.reminder_confirm_receipt(uuid,uuid,uuid,text,numeric,date,text,jsonb,jsonb),
 public.reminder_confirm_distribution(uuid,uuid,uuid,jsonb,jsonb),
 public.reminder_pay_card(uuid,uuid,uuid,uuid,uuid,integer,uuid,numeric,date,text),
 public.reminder_reverse_application(uuid,uuid,uuid,text),
 public.reminder_direct_participant_payment(uuid,uuid,uuid,uuid,uuid,uuid,numeric,date,text),
 public.reminder_manage_setup(uuid,text,jsonb)
 to authenticated;
commit;
