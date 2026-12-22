-- SQL Editor de Supabase: ejecutar completo sobre el esquema legado.
-- Una sola sentencia SELECT, una sola fotografía MVCC. Todos los montos en centavos.
-- No incluye nombres, notas, bancos, cuentas ni tarjetas identificables en la salida.
with
cases as (select id, owner_id, case_type from public.reminder_shared_cases),
people as (select p.* from public.reminder_case_participants p join cases c on c.id=p.case_id and c.owner_id=p.owner_id),
purchases as (select p.*, c.case_type from public.reminder_shared_purchases p join cases c on c.id=p.case_id and c.owner_id=p.owner_id),
payments as (select p.*, round(p.amount*100)::bigint cents from public.reminder_shared_payments p join people h on h.id=p.participant_id and h.case_id=p.case_id and h.owner_id=p.owner_id),
funds as (select a.id,a.owner_id,a.case_id,a.payment_id,a.amount,a.allocated_at,a.destination_type,a.card_id,a.account_id,p.participant_id,round(a.amount*100)::bigint cents from public.reminder_fund_allocations a join payments p on p.id=a.payment_id and p.case_id=a.case_id and p.owner_id=a.owner_id),
shares as (
 select p.id purchase_id,p.case_id,p.owner_id,p.card_id,p.purchase_date,p.first_installment_date,p.case_type,
 h.id participant_id, s.id share_id, round(s.amount*100)::bigint stored_cents,round(p.amount*100)::bigint nominal,
 case when p.case_type='shared' then 1 else greatest(1,p.installment_count) end installments,
 case when p.case_type='shared' then ceil(round(p.amount*100)/count(*) over(partition by p.id))::bigint else coalesce(round(s.amount*100),0)::bigint end assigned
 from purchases p join people h on h.case_id=p.case_id and h.owner_id=p.owner_id
 left join public.reminder_purchase_shares s on s.purchase_id=p.id and s.participant_id=h.id and s.owner_id=p.owner_id
),
quotas as (
 select s.*, n installment_number,
 case when case_type='shared' then purchase_date else (first_installment_date+make_interval(months=>n-1))::date end due_date,
 assigned/installments + (n<=assigned%installments)::int assigned_cents,
 nominal/installments + (n<=nominal%installments)::int nominal_cents
 from shares s cross join lateral generate_series(1,s.installments) n
),
ordered as (
 select q.*,
 coalesce(sum(assigned_cents) over(partition by owner_id,case_id,participant_id order by due_date,purchase_date desc,purchase_id,installment_number rows between unbounded preceding and 1 preceding),0) before_received,
 coalesce(sum(assigned_cents) over(partition by owner_id,case_id,participant_id,card_id order by due_date,purchase_date desc,purchase_id,installment_number rows between unbounded preceding and 1 preceding),0) before_card
 from quotas q
),
received_totals as (select owner_id,case_id,participant_id,sum(cents) total from payments group by 1,2,3),
card_totals as (select owner_id,case_id,participant_id,card_id,sum(cents) total from funds where destination_type='card' and card_id is not null group by 1,2,3,4),
-- Referencia del portal: aplicar el total acumulado al calendario en orden de vencimiento.
reference as (
 select q.*, greatest(0,least(assigned_cents,coalesce(r.total,0)-before_received)) received_before,
 case when case_type='shared' then null else greatest(0,least(assigned_cents,coalesce(t.total,0)-before_card)) end card_before
 from ordered q left join received_totals r using(owner_id,case_id,participant_id)
 left join card_totals t using(owner_id,case_id,participant_id,card_id)
),
-- Propuesta: intersección de intervalos, atribuye cada fuente una sola vez (FIFO).
payment_ranges as (
 select p.*, sum(cents) over(partition by owner_id,case_id,participant_id order by paid_at,id) range_end from payments p
),
card_ranges as (
 select f.*, sum(cents) over(partition by owner_id,case_id,participant_id,card_id order by allocated_at,id) range_end from funds f where destination_type='card' and card_id is not null
),
compared as (
 select q.*,
 coalesce((select sum(greatest(0,least(p.range_end,q.before_received+q.assigned_cents)-greatest(p.range_end-p.cents,q.before_received))) from payment_ranges p where (p.owner_id,p.case_id,p.participant_id)=(q.owner_id,q.case_id,q.participant_id) and p.range_end>q.before_received and p.range_end-p.cents<q.before_received+q.assigned_cents),0) received_proposed,
 coalesce((select sum(greatest(0,least(f.range_end,q.before_card+q.assigned_cents)-greatest(f.range_end-f.cents,q.before_card))) from card_ranges f where (f.owner_id,f.case_id,f.participant_id,f.card_id)=(q.owner_id,q.case_id,q.participant_id,q.card_id) and f.range_end>q.before_card and f.range_end-f.cents<q.before_card+q.assigned_cents),0) card_proposed
 from reference q
),
comparison as (
 select q.*, received_proposed-received_before delta_received,card_proposed-card_before delta_card,
 case when case_type='shared' then null else least(nominal_cents,sum(card_before) over(partition by purchase_id,installment_number)) end displayed_card_before,
 least(nominal_cents,sum(card_proposed) over(partition by purchase_id,installment_number)) displayed_card_proposed
 from compared q
),
participant_debts as (select owner_id,case_id,participant_id,sum(assigned_cents) assigned,sum(received_proposed) applied from comparison group by 1,2,3),
card_debts as (select owner_id,case_id,participant_id,card_id,sum(card_proposed) applied from comparison group by 1,2,3,4),
issues as (
 select case_id, purchase_id,participant_id,null::int installment_number,null::date due_date,'responsabilidad faltante o distinta del reparto' reason,stored_cents-assigned delta_cents from shares where share_id is null or stored_cents<>assigned
 union all select p.case_id,p.id,null,null,null,'compra sin responsables',null from purchases p where not exists(select 1 from shares s where s.purchase_id=p.id)
 union all select case_id,purchase_id,null,null,null,'responsabilidades tasa cero no suman compra',sum(assigned)-max(nominal) from shares where case_type='installment' group by case_id,purchase_id having sum(assigned)<>max(nominal)
 union all select case_id,null,null,null,due_date,'vencimientos coincidentes: confirmar orden histórico',null from quotas group by case_id,due_date having count(distinct purchase_id)>1
 union all select c.id,null,null,null,null,'compartida: cobertura por compra inferida; confirmar atribución',null from cases c where c.case_type='shared'
 union all select r.case_id,null,r.participant_id,null,null,'crédito recibido excedente sin obligación atribuida',r.total-coalesce(d.applied,0) from received_totals r left join participant_debts d using(owner_id,case_id,participant_id) where r.total>coalesce(d.applied,0)
 union all select t.case_id,null,t.participant_id,null,null,'excedente TC vinculado a su tarjeta original (ID interno '||t.card_id||')',t.total-coalesce(d.applied,0) from card_totals t left join card_debts d using(owner_id,case_id,participant_id,card_id) where t.total>coalesce(d.applied,0)
 union all select f.case_id,null,f.participant_id,null,null,'abono TC sin tarjeta identificada (destino '||f.id||')',f.cents from funds f where destination_type='card' and card_id is null
 union all select p.case_id,null,p.participant_id,null,null,'aporte sobredestinado (aporte '||p.id||')',sum(f.cents)-p.cents from payments p join funds f on f.payment_id=p.id group by p.id,p.case_id,p.participant_id,p.cents having sum(f.cents)>p.cents
 union all select p.case_id,null,p.participant_id,null,null,'pago directo sin destino TC coincidente (aporte '||p.id||')',p.cents-coalesce((select sum(f.cents) from funds f where f.payment_id=p.id and f.destination_type='card' and f.card_id=p.card_id),0) from payments p where p.route='direct_card' and (p.card_id is null or p.cents<>coalesce((select sum(f.cents) from funds f where f.payment_id=p.id and f.destination_type='card' and f.card_id=p.card_id),0))
 union all select p.case_id,p.id,null,null,null,'referencia de compra o tarjeta incompatible',null from public.reminder_shared_purchases p where not exists(select 1 from purchases v where v.id=p.id) or (p.card_id is not null and not exists(select 1 from public.reminder_credit_cards c where c.id=p.card_id and c.owner_id=p.owner_id))
 union all select p.case_id,null,p.id,null,null,'responsable de caso incompatible',null from public.reminder_case_participants p where not exists(select 1 from people v where v.id=p.id)
 union all select p.case_id,null,p.participant_id,null,null,'aporte con referencias incompatibles',null from public.reminder_shared_payments p where not exists(select 1 from payments v where v.id=p.id) or (p.card_id is not null and not exists(select 1 from public.reminder_credit_cards c where c.id=p.card_id and c.owner_id=p.owner_id)) or (p.account_id is not null and not exists(select 1 from public.reminder_savings_accounts a where a.id=p.account_id and a.owner_id=p.owner_id))
 union all select a.case_id,null,null,null,null,'destino con referencias incompatibles',null from public.reminder_fund_allocations a where not exists(select 1 from funds v where v.id=a.id) or (a.card_id is not null and not exists(select 1 from public.reminder_credit_cards c where c.id=a.card_id and c.owner_id=a.owner_id)) or (a.account_id is not null and not exists(select 1 from public.reminder_savings_accounts b where b.id=a.account_id and b.owner_id=a.owner_id))
 union all select p.case_id,s.purchase_id,s.participant_id,null,null,'responsabilidad con referencias incompatibles',null from public.reminder_purchase_shares s join public.reminder_shared_purchases p on p.id=s.purchase_id where not exists(select 1 from shares v where v.share_id=s.id)
 union all select null,null,null,null,null,'esquema financiero nuevo presente: confirmar estado antes de interpretar historial legado',null where to_regclass('public.reminder_obligation_applications') is not null or to_regclass('public.reminder_payment_receipts') is not null
),
classified as (
 select q.*, (delta_received<>0 or coalesce(delta_card,0)<>0 or coalesce(displayed_card_before<>displayed_card_proposed,false)) different,
 exists(select 1 from issues i where i.case_id=q.case_id or i.case_id is null) or case_type='shared' pending_review
 from comparison q
),
summary as (
 select jsonb_build_object(
 'cases',(select count(*) from cases),'cases_pending',(select count(*) from cases c where exists(select 1 from issues i where i.case_id=c.id or i.case_id is null) or c.case_type='shared' or exists(select 1 from classified q where q.case_id=c.id and q.different)),
 'obligations',count(*),'matching_verified',count(*) filter(where not different and not pending_review),'different',count(*) filter(where different),'pending_review',count(*) filter(where pending_review and not different),
 'assigned_cents',coalesce(sum(assigned_cents),0),'received_original_cents',(select coalesce(sum(round(amount*100)),0) from public.reminder_shared_payments),
 'received_covered_before_cents',coalesce(sum(received_before),0),'received_covered_proposed_cents',coalesce(sum(received_proposed),0),
 'pending_before_cents',coalesce(sum(assigned_cents-received_before),0),'pending_proposed_cents',coalesce(sum(assigned_cents-received_proposed),0),
 'card_original_cents',(select coalesce(sum(round(amount*100)),0) from public.reminder_fund_allocations where destination_type='card'),
 'card_comparable_before_cents',coalesce(sum(card_before),0),'card_comparable_proposed_cents',coalesce(sum(card_proposed) filter(where case_type='installment'),0),'card_shared_inferred_cents',coalesce(sum(card_proposed) filter(where case_type='shared'),0),
 'funds_unallocated_net_cents',(select coalesce(sum(round(amount*100)),0) from public.reminder_shared_payments)-(select coalesce(sum(round(amount*100)),0) from public.reminder_fund_allocations),
 'issues',(select count(*) from issues)) result from classified
)
select 'resumen' tipo, result detalle from summary
union all
select 'pendiente',jsonb_strip_nulls(jsonb_build_object('case_id',case_id,'purchase_id',purchase_id,'participant_id',participant_id,'quota',installment_number,'due_date',due_date,'reason',reason,'delta_cents',delta_cents)) from issues
union all
select 'diferencia_cuota',jsonb_build_object('case_id',case_id,'purchase_id',purchase_id,'participant_id',participant_id,'quota',installment_number,'due_date',due_date,'assigned_cents',assigned_cents,'received_before',received_before,'received_proposed',received_proposed,'delta_received_cents',delta_received,'card_before',card_before,'card_proposed',card_proposed,'delta_card_cents',delta_card,'displayed_card_before',displayed_card_before,'displayed_card_proposed',displayed_card_proposed) from classified where different;
