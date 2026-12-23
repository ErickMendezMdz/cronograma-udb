-- Solo lectura. Ejecutar en el proyecto de producción antes de habilitar Dot.
-- Devuelve únicamente comprobaciones del vínculo y conteos por tipo.
begin read only;
with members as (
 select u.id from auth.users u
 where exists(select 1 from public.pretty_salon_team_members m where lower(m.email)=lower(u.email))
 and not exists(select 1 from reminder_dot_private.identities i where i.dot_id=u.id)
), movements as (
 select owner_id,'transacciones' as tipo,transaction_date as fecha from public.pretty_salon_transactions
 union all select owner_id,'traslados',transfer_date from public.pretty_salon_cash_transfers
 union all select owner_id,'abonos',payment_date from public.pretty_salon_expense_payments
 union all select owner_id,'prestamos',movement_date from public.pretty_salon_loan_movements
), history as (
 select tipo,count(*) as total,
 count(*) filter(where not exists(select 1 from members m where m.id=movements.owner_id)) as fuera_del_equipo,
 min(fecha) filter(where not exists(select 1 from members m where m.id=movements.owner_id)) as desde,
 max(fecha) filter(where not exists(select 1 from members m where m.id=movements.owner_id)) as hasta
 from movements group by tipo
), binding as (
 select exists (
   select 1 from reminder_dot_private.identities i
   join auth.users d on d.id=i.dot_id join auth.users o on o.id=i.owner_id
   join public.pretty_salon_team_members m on lower(m.email)=lower(o.email) and m.role='owner'
   where d.email='dot-portal@example.com'
 ) as dot_vinculado_al_propietario,
 exists(select 1 from public.pretty_salon_team_members m where lower(m.email)='dot-portal@example.com') as dot_es_miembro
)
select jsonb_build_object('vinculo',(select to_jsonb(b) from binding b),
 'historial',coalesce((select jsonb_agg(to_jsonb(h) order by tipo) from history h),'[]'::jsonb)) as revision;
commit;
