-- SQL Editor: comprobación independiente posterior a la persistencia, solo lectura.
-- No depende de ninguna tabla temporal ni sesión anterior. No modifica datos.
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

),
classified as (
 select q.*, (delta_received<>0 or coalesce(delta_card,0)<>0 or coalesce(displayed_card_before<>displayed_card_proposed,false)) different,
 exists(select 1 from issues i where i.case_id=q.case_id or i.case_id is null) or case_type='shared' pending_review
 from comparison q
),
-- Solo se reconstruye un caso sin ninguna operación financiera explícita previa.
case_state as (
 select c.*,
 exists(select 1 from public.reminder_financial_operations o where o.owner_id=c.owner_id and o.operation_type='historical_reconstruction' and o.result @> jsonb_build_array(jsonb_build_object('caseId',c.id))) reconstructed,
 exists(select 1 from public.reminder_obligation_applications a where a.case_id=c.id) or
 exists(select 1 from public.reminder_card_applications a where a.case_id=c.id) or
 exists(select 1 from public.reminder_shared_payments p where p.case_id=c.id and (p.operation_id is not null or p.receipt_id is not null)) or
 exists(select 1 from public.reminder_fund_allocations f where f.case_id=c.id and (f.operation_id is not null or f.source_type<>'legacy' or f.reversed_at is not null)) managed
 from cases c
),
case_decision as (
 select c.*, coalesce((select jsonb_agg(distinct i.reason order by i.reason) from issues i where i.case_id=c.id or i.case_id is null),'[]'::jsonb) ||
 case when exists(select 1 from classified q where q.case_id=c.id and q.different) then '["diferencia monetaria por cuota"]'::jsonb else '[]'::jsonb end ||
 -- Las fuentes reconstruidas quedan protegidas y el abono manual solo consume aplicaciones confirmadas.
 -- Mantener en legado cualquier aporte con fondos todavía disponibles evita inmovilizarlos.
 case when exists(select 1 from payments p where p.case_id=c.id and p.cents>(select coalesce(sum(f.cents),0) from funds f where f.payment_id=p.id))
 then '["fondos históricos sin destinar; la reconstrucción impediría destinarlos con el formulario tradicional"]'::jsonb else '[]'::jsonb end reasons
 from case_state c
),
-- Cada intervalo fuente se corta por obligación; los montos de TC se conservan por tarjeta.
application_rows as (
 select q.owner_id,q.case_id,q.purchase_id,q.participant_id,q.installment_number,p.id payment_id,
 (least(p.range_end,q.before_received+q.assigned_cents)-greatest(p.range_end-p.cents,q.before_received))::bigint cents
 from ordered q join payment_ranges p on (p.owner_id,p.case_id,p.participant_id)=(q.owner_id,q.case_id,q.participant_id)
 and p.range_end>q.before_received and p.range_end-p.cents<q.before_received+q.assigned_cents
 where q.assigned_cents>0
),
card_rows as (
 select q.owner_id,q.case_id,q.purchase_id,q.participant_id,q.installment_number,f.payment_id,f.id fund_allocation_id,q.card_id,
 (least(f.range_end,q.before_card+q.assigned_cents)-greatest(f.range_end-f.cents,q.before_card))::bigint cents
 from ordered q join card_ranges f on (f.owner_id,f.case_id,f.participant_id,f.card_id)=(q.owner_id,q.case_id,q.participant_id,q.card_id)
 and f.range_end>q.before_card and f.range_end-f.cents<q.before_card+q.assigned_cents
 where q.assigned_cents>0
),
plan as (
select c.id case_id,c.owner_id,
 case when c.reconstructed then 'ya_reconstruido'
 when c.managed or jsonb_array_length(c.reasons)>0 then 'pendiente'
 when not exists(select 1 from payments p where p.case_id=c.id) then 'apto_sin_movimientos'
 else 'apto' end status,
 c.reasons || case when c.managed and not c.reconstructed then '["movimientos explícitos previos; revisar por separado"]'::jsonb else '[]'::jsonb end reasons,
 coalesce((select jsonb_agg(to_jsonb(q) order by q.purchase_id,q.participant_id,q.installment_number) from classified q where q.case_id=c.id),'[]'::jsonb) quotas,
 coalesce((select jsonb_agg(to_jsonb(a) order by a.payment_id,a.purchase_id,a.installment_number) from application_rows a where a.case_id=c.id),'[]'::jsonb) applications,
 coalesce((select jsonb_agg(to_jsonb(a) order by a.fund_allocation_id,a.purchase_id,a.installment_number) from card_rows a where a.case_id=c.id),'[]'::jsonb) card_applications,
 null::uuid operation_id
 from case_decision c),
checked as (
 select s.*,case when status='ya_reconstruido' and (jsonb_array_length(reasons)>0
 or applications is distinct from coalesce((select jsonb_agg(jsonb_build_object('owner_id',a.owner_id,'case_id',a.case_id,'purchase_id',a.purchase_id,'participant_id',a.participant_id,'installment_number',a.installment_number,'payment_id',a.payment_id,'cents',(a.amount*100)::bigint) order by a.payment_id,a.purchase_id,a.installment_number)
    from public.reminder_obligation_applications a where a.case_id=s.case_id and a.origin='historical_reconstructed' and a.reversed_at is null),'[]'::jsonb)
 or card_applications is distinct from coalesce((select jsonb_agg(jsonb_build_object('owner_id',a.owner_id,'case_id',a.case_id,'purchase_id',a.purchase_id,'participant_id',a.participant_id,'installment_number',a.installment_number,'payment_id',a.payment_id,'fund_allocation_id',a.fund_allocation_id,'card_id',a.card_id,'cents',(a.amount*100)::bigint) order by a.fund_allocation_id,a.purchase_id,a.installment_number)
    from public.reminder_card_applications a where a.case_id=s.case_id and a.origin='historical_reconstructed'),'[]'::jsonb)
 or exists(select 1 from public.reminder_obligation_applications a where a.case_id=s.case_id and a.origin='confirmed')
 or exists(select 1 from public.reminder_card_applications a where a.case_id=s.case_id and a.origin='confirmed')) then 'pendiente_previo_incompatible'
 when s.status='apto' then 'apto_sin_reconstruir' else s.status end verified_status
 from plan s
),
current_digest as (
 select encode(sha256(convert_to(jsonb_build_array(
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_credit_cards t),
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_savings_accounts t),
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_shared_cases t),
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_case_participants t),
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_shared_purchases t),
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_purchase_shares t),
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_shared_payments t),
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_fund_allocations t),
 (select jsonb_agg(to_jsonb(t) order by id) from public.reminder_payment_receipts t)
)::text,'UTF8')),'hex') as digest
),
audit_digests as (
 select entry->>'sourceDigest' digest from public.reminder_financial_operations o
 cross join lateral jsonb_array_elements(case when jsonb_typeof(o.result)='array' then o.result else '[]'::jsonb end) entry
 where o.operation_type='historical_reconstruction'
),
report as (
 select 'resumen' tipo,jsonb_build_object('casos',count(*),
 'reconstruidos_verificados',count(*) filter(where verified_status='ya_reconstruido'),
 'pendientes',count(*) filter(where verified_status='pendiente'),
 'aptos_sin_reconstruir',count(*) filter(where verified_status='apto_sin_reconstruir'),
 'previos_incompatibles',count(*) filter(where verified_status='pendiente_previo_incompatible'),
 'aptos_sin_movimientos',count(*) filter(where verified_status='apto_sin_movimientos'),
 'operaciones_historicas',(select count(*) from public.reminder_financial_operations where operation_type='historical_reconstruction'),
 'aplicaciones_historicas',(select count(*) from public.reminder_obligation_applications where origin='historical_reconstructed'),
 'coberturas_tc_historicas',(select count(*) from public.reminder_card_applications where origin='historical_reconstructed'),
 'recepciones',(select count(*) from public.reminder_payment_receipts),
 'fuentes_originales_intactas',(select case when count(*)=0 or count(a.digest)<>count(*) then null else bool_and(a.digest=d.digest) end from audit_digests a cross join current_digest d),
 'diferencias_casos_reconstruidos_centavos',case when count(*) filter(where verified_status='pendiente_previo_incompatible')=0 then 0 else null end) detalle from checked
 union all select 'caso',jsonb_build_object('case_id',case_id,'estado',verified_status,'motivos',reasons,'obligaciones',jsonb_array_length(quotas)) from checked
)
select tipo,detalle from report order by case when tipo='resumen' then 0 else 1 end,detalle->>'case_id';
