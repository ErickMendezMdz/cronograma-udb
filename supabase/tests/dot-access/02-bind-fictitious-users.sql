-- Ejecutar tras crear y confirmar los tres usuarios ficticios en Supabase Auth.
begin;
do $$
declare v_dot uuid; v_owner uuid; v_other uuid;
begin
 select id into strict v_dot from auth.users where email='dot-probe@example.com';
 select id into strict v_owner from auth.users where email='erick-probe@example.com';
 select id into strict v_other from auth.users where email='other-probe@example.com';
 insert into dot_probe_private.identities(dot_id,owner_id) values(v_dot,v_owner);
 insert into dot_probe_private.obligations(owner_id,label,pending_cents) values(v_owner,'Cuota ficticia A',5000),(v_other,'Cuota ficticia ajena',9000);
end $$;
commit;
