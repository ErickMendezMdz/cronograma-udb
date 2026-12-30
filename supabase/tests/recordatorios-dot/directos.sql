\set ON_ERROR_STOP on
-- Reutilizar el entorno de compras, incluidos los permisos y las demás integraciones.
\ir purchases.sql
\ir ../../recordatorios_dot_directos.sql
\ir ../../recordatorios_dot_directos.sql
insert into public.reminder_credit_cards(id,owner_id,name,cut_day,due_day)
values(fixture.id(401),fixture.id(1),'Cuscatlán Platinum',10,20);
insert into public.reminder_shared_cases(id,owner_id,title,case_type)
values(fixture.id(402),fixture.id(1),'Compras de Erick','installment');
insert into public.reminder_case_participants(id,owner_id,case_id,name)
values(fixture.id(403),fixture.id(1),fixture.id(402),'Erick');
insert into public.reminder_shared_purchases(id,owner_id,case_id,card_id,description,purchase_date,
  amount,first_opportunity,second_opportunity,installment_count,first_installment_date)
values(fixture.id(404),fixture.id(1),fixture.id(402),fixture.id(401),'Compra de cartera con intereses',
  '2026-11-20',480.84,'2026-12-15','2027-01-15',4,'2026-12-15');
insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount)
values(fixture.id(1),fixture.id(404),fixture.id(403),480.84);

create function fixture.direct(p_ref text,p_amount numeric,p_card integer default 401) returns jsonb language sql as $$
  select public.reminder_dot_submit_direct(p_ref,fixture.id(402),fixture.id(404),fixture.id(403),
    fixture.id(p_card),p_amount,'2026-12-20')
$$;
create function fixture.direct_decide(p jsonb,decision text default 'approved',distinct_payment boolean default false)
returns jsonb language sql as $$
  select public.reminder_dot_direct_decide((p->>'id')::uuid,(p->>'revision')::integer,p->'preview',decision,distinct_payment)
$$;
select fixture.assert_true(not has_table_privilege('reminder_dot','reminder_dot_private.direct_proposals','select,insert,update,delete')
  and not has_table_privilege('authenticated','reminder_dot_private.direct_proposals','select,insert,update,delete'),
  'Solo se accede a propuestas mediante RPC');
create function fixture.direct_review(p_reference text) returns jsonb language sql as $$
  select row from jsonb_array_elements(public.reminder_dot_direct_list()) row where row->>'reference'=p_reference
$$;
select count(*) as initial_receipts from public.reminder_payment_receipts where owner_id=fixture.id(1) \gset
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.assert_true(public.reminder_dot_direct_cards() @> jsonb_build_array(jsonb_build_object(
  'purchase_id',fixture.id(404),'card_id',fixture.id(401),'name','Cuscatlán Platinum'))
  and not public.reminder_dot_direct_cards() @> jsonb_build_array(jsonb_build_object('card_id',fixture.id(22))),
  'Solo tarjetas de obligaciones propias');
insert into fixture.drafts values(401,fixture.direct(' FICTICIO-01 ',120.21));
select fixture.assert_true(fixture.draft(401)=fixture.direct('ficticio-01',120.21)
  and fixture.draft(401)->>'status'='pending' and fixture.draft(401)->'applications' @>
  '[{"due_date":"2026-12-15","installment_number":1,"amount_cents":12021,"pending_after_cents":0}]',
  'Diciembre propuesto por $120.21 con reintento idéntico');
select fixture.expect_error('Referencia en conflicto','PT409',$$select fixture.direct('FICTICIO-01',20)$$);
select fixture.expect_error('Tarjeta ajena','22023',$$select fixture.direct('x',20,22)$$);
select fixture.expect_error('Tarjeta incorrecta','22023',$$select fixture.direct('x',20,21)$$);
select fixture.expect_error('Exceso','22023',$$select fixture.direct('x',480.85)$$);
select fixture.expect_error('Fracción de centavo','22023',$$select fixture.direct('x',1.001)$$);
select fixture.expect_error('Dot no lista como dueño','42501',$$select public.reminder_dot_direct_list()$$);
select fixture.expect_error('Dot no aprueba','42501',$$select fixture.direct_decide(fixture.draft(401))$$);
select fixture.expect_error('Dot no ejecuta pagos','42501',$$select public.reminder_direct_participant_payment(
  fixture.id(1),fixture.id(405),fixture.id(402),fixture.id(404),fixture.id(403),fixture.id(401),120.21,'2026-12-20','x')$$);
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(2)::text,false);
select fixture.assert_true(public.reminder_dot_direct_list()='[]','Otro propietario no ve el borrador');
select fixture.expect_error('Otro propietario no aprueba','42501',$$select fixture.direct_decide(fixture.draft(401))$$);
reset role;
-- Una propuesta pendiente de la versión anterior se puede aprobar sin recrearla.
\ir ../../recordatorios_dot_directos_multiple.sql
\ir ../../recordatorios_dot_directos_multiple.sql
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.assert_true(not exists(select from public.reminder_shared_payments where case_id=fixture.id(402))
  and not exists(select from public.reminder_card_applications where case_id=fixture.id(402))
  and (select count(*)=:initial_receipts from public.reminder_payment_receipts),'La propuesta no contabiliza dinero');
insert into fixture.drafts values(402,public.reminder_dot_direct_list()->0);
select fixture.expect_error('Resumen alterado','PT409',$$select fixture.direct_decide(
  jsonb_set(fixture.draft(402),'{preview,card}','"Otra"'))$$);
insert into fixture.drafts values(403,fixture.direct_decide(fixture.draft(402)));
select fixture.assert_true(fixture.draft(403)->>'status'='approved' and fixture.direct_decide(fixture.draft(402))=fixture.draft(403)
  and (select count(*)=1 and sum(amount)=120.21 from public.reminder_shared_payments
    where case_id=fixture.id(402) and route='direct_card' and card_id=fixture.id(401)
      and receipt_id is null and account_id is null and notes='ficticio-01'
      and operation_id=(fixture.draft(403)->>'id')::uuid and id=(fixture.draft(403)->>'payment_id')::uuid)
  and (select count(*)=1 and sum(amount)=120.21 and max(installment_number)=1 from public.reminder_obligation_applications
    where purchase_id=fixture.id(404) and reversed_at is null)
  and (select count(*)=1 and sum(amount)=120.21 and max(installment_number)=1 from public.reminder_card_applications
    where purchase_id=fixture.id(404) and card_id=fixture.id(401))
  and (select count(*)=:initial_receipts from public.reminder_payment_receipts),
  'Diciembre pagado y abonado una sola vez. Enero intacto. Sin recepción');
select fixture.assert_true(public.reminder_financial_snapshot(fixture.id(1))->'coverage' @>
  jsonb_build_array(jsonb_build_object('purchase_id',fixture.id(404),'installment_number',1,
    'received_cents',12021,'card_cents',12021)),'Cobertura visible en el portal');

-- Primer pago manual y parcial sobre otra compra sin historial.
select public.reminder_direct_participant_payment(fixture.id(1),fixture.id(410),fixture.id(32),fixture.id(52),
  fixture.id(43),fixture.id(21),10.50,'2026-12-20','manual-01');
select fixture.assert_true((select count(*)=1 and sum(amount)=10.50 and max(installment_number)=1
  from public.reminder_card_applications where purchase_id=fixture.id(52))
  and (select count(*)=1 and sum(amount)=10.50 from public.reminder_obligation_applications where purchase_id=fixture.id(52)),
  'Primer aporte manual parcial con saldo restante de $19.50');
select fixture.expect_error('Manual excede saldo','22023',$$select public.reminder_direct_participant_payment(
  fixture.id(1),fixture.id(411),fixture.id(32),fixture.id(52),fixture.id(43),fixture.id(21),49.51,'2026-12-20','x')$$);

set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.assert_true(fixture.direct('ficticio-01',120.21)->>'status'='approved','Reintento de Dot tras la aprobación');
select fixture.assert_true(fixture.direct('ficticio-02',150)->'applications' @>
  '[{"installment_number":2,"amount_cents":12021},{"installment_number":3,"amount_cents":2979,"pending_after_cents":9042}]',
  'Enero seguía pendiente y el nuevo pago cubre enero y parte de febrero');
insert into fixture.drafts values(404,fixture.direct('ficticio-03',120.21));
select fixture.direct('ficticio-04',30);
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
insert into fixture.drafts values(405,fixture.direct_review('ficticio-03'));
select fixture.expect_error('Coincidencia exige revisión','PT409',$$select fixture.direct_decide(fixture.draft(405))$$);
select fixture.direct_decide(fixture.draft(405),'rejected');
insert into fixture.drafts values(406,fixture.direct_review('ficticio-02'));
insert into fixture.drafts values(407,fixture.direct_decide(fixture.direct_review('ficticio-04')));
select fixture.assert_true(fixture.draft(407)->>'status'='approved','Pago parcial aprobado');
insert into fixture.drafts values(408,fixture.direct_decide(fixture.draft(406)));
select fixture.assert_true(fixture.draft(408)->>'status'='review_required' and fixture.draft(408)->>'revision'='2'
  and fixture.draft(408)->'preview'->'applications' @>
    '[{"installment_number":2,"amount_cents":9021},{"installment_number":3,"amount_cents":5979}]'
  and (select sum(amount)=150.21 from public.reminder_card_applications where purchase_id=fixture.id(404)),
  'Cambio de saldo obliga a revisar la nueva distribución sin escribir');
select fixture.expect_error('Revisión vencida','PT409',$$select fixture.direct_decide(fixture.draft(406))$$);
select fixture.direct_decide(fixture.draft(408));
select fixture.assert_true((select sum(amount)=300.21 and count(*)=4 from public.reminder_card_applications where purchase_id=fixture.id(404))
  and (select sum(amount)=300.21 and count(*)=4 from public.reminder_obligation_applications where purchase_id=fixture.id(404))
  and (select count(*)=:initial_receipts from public.reminder_payment_receipts),'Varias cuotas y parcial con igual cobertura de TC y obligación');
reset role;
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.direct('ficticio-05',10);
reset role;
update reminder_dot_private.identities set active=false where dot_id=fixture.id(3);
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.expect_error('Acceso revocado','42501',$$select fixture.direct_decide(fixture.direct_review('ficticio-05'))$$);
reset role;

-- Segunda transferencia sobre un caso ficticio sin historial.
update reminder_dot_private.identities set active=true where dot_id=fixture.id(3);
insert into public.reminder_shared_cases(id,owner_id,title,case_type)
values(fixture.id(501),fixture.id(1),'Compras de Erick','installment');
insert into public.reminder_case_participants(id,owner_id,case_id,name)
values(fixture.id(502),fixture.id(1),fixture.id(501),'Erick');
insert into public.reminder_shared_purchases(id,owner_id,case_id,card_id,description,purchase_date,
  amount,first_opportunity,second_opportunity,installment_count,first_installment_date)
values
  (fixture.id(503),fixture.id(1),fixture.id(501),fixture.id(401),'Compra de cartera','2026-11-20',
    240.42,'2026-12-15','2027-01-15',2,'2026-12-15'),
  (fixture.id(504),fixture.id(1),fixture.id(501),fixture.id(401),'Galvanissa','2026-11-21',
    26.26,'2026-12-15','2027-01-15',2,'2026-12-15'),
  (fixture.id(505),fixture.id(1),fixture.id(501),fixture.id(21),'Otra tarjeta','2026-11-21',
    26.26,'2026-12-15','2027-01-15',2,'2026-12-15');
insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount)
values (fixture.id(1),fixture.id(503),fixture.id(502),240.42),
       (fixture.id(1),fixture.id(504),fixture.id(502),26.26),
       (fixture.id(1),fixture.id(505),fixture.id(502),26.26);

create function fixture.targets() returns jsonb language sql as $$
  select jsonb_build_array(
    jsonb_build_object('case_id',fixture.id(501),'purchase_id',fixture.id(503),'participant_id',fixture.id(502),'amount',120.21),
    jsonb_build_object('case_id',fixture.id(501),'purchase_id',fixture.id(504),'participant_id',fixture.id(502),'amount',13.13))
$$;
create function fixture.transfer(p_ref text,p_targets jsonb default fixture.targets(),p_amount numeric default 133.34)
returns jsonb language sql as $$
  select public.reminder_dot_submit_direct_multi(p_ref,fixture.id(401),p_amount,'2026-12-22',p_targets)
$$;
create function fixture.fail_second_card() returns trigger language plpgsql as $$
begin
  if new.purchase_id=fixture.id(504) then raise exception 'Fallo simulado al aplicar el segundo abono'; end if;
  return new;
end $$;
create trigger fail_second_card before insert on public.reminder_card_applications
  for each row execute function fixture.fail_second_card();
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.expect_error('Suma incorrecta','22023',$$select fixture.transfer('suma',fixture.targets(),133.33)$$);
select fixture.expect_error('Compra repetida','22023',$$select fixture.transfer('repetida',
  jsonb_set(fixture.targets(),'{1,purchase_id}',to_jsonb(fixture.id(503))))$$);
select fixture.expect_error('Otra tarjeta','22023',$$select fixture.transfer('tarjeta',
  jsonb_set(fixture.targets(),'{1,purchase_id}',to_jsonb(fixture.id(505))))$$);
select fixture.expect_error('Exceso en una compra aunque alcance el saldo global','22023',$$select fixture.transfer('exceso',
  jsonb_set(jsonb_set(fixture.targets(),'{0,amount}','100'),'{1,amount}','33.34'))$$);
select fixture.expect_error('Fracción de centavo en el reparto','22023',$$select fixture.transfer('centavos',
  jsonb_set(jsonb_set(fixture.targets(),'{0,amount}','120.211'),'{1,amount}','13.129'))$$);
insert into fixture.drafts values(501,fixture.transfer(' TC-133 '));
select fixture.assert_true(fixture.draft(501)=fixture.transfer('tc-133',jsonb_build_array(fixture.targets()->1,fixture.targets()->0))
  and fixture.draft(501)->'applications' @> '[{"amount_cents":12021,"installment_number":1},{"amount_cents":1313,"installment_number":1}]',
  'Una referencia y reparto idéntico incluso con el orden invertido');
select fixture.expect_error('Misma referencia y total con otro reparto','PT409',$$select fixture.transfer('tc-133',
  jsonb_set(jsonb_set(fixture.targets(),'{0,amount}','120.20'),'{1,amount}','13.14'))$$);
select fixture.expect_error('La referencia no se puede reutilizar con una sola compra','PT409',$$
  select public.reminder_dot_submit_direct('tc-133',fixture.id(501),fixture.id(503),fixture.id(502),fixture.id(401),133.34,'2026-12-22')$$);
select fixture.expect_error('Dot no ejecuta la transferencia','42501',$$select fixture.direct_decide(fixture.draft(501))$$);
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(2)::text,false);
select fixture.expect_error('Otro usuario no aprueba','42501',$$select fixture.direct_decide(fixture.draft(501))$$);
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
insert into fixture.drafts values(502,fixture.direct_review('tc-133'));
select fixture.expect_error('Fallo al abonar la segunda compra','P0001',$$select fixture.direct_decide(fixture.draft(502))$$);
select fixture.assert_true(fixture.direct_review('tc-133')->>'status'='pending'
  and not exists(select from public.reminder_shared_payments where case_id=fixture.id(501))
  and not exists(select from public.reminder_card_applications where case_id=fixture.id(501))
  and not exists(select from public.reminder_obligation_applications where case_id=fixture.id(501))
  and not exists(select from public.reminder_fund_allocations where case_id=fixture.id(501))
  and not exists(select from public.reminder_financial_operations where id=(fixture.draft(502)->>'id')::uuid),
  'El fallo revierte la operación completa');
reset role;
drop trigger fail_second_card on public.reminder_card_applications;
set role authenticated;
insert into fixture.drafts values(503,fixture.direct_decide(fixture.draft(502)));
select fixture.assert_true(fixture.draft(503)->>'status'='approved' and fixture.direct_decide(fixture.draft(502))=fixture.draft(503)
  and (select count(*)=1 and sum(amount)=133.34 from public.reminder_shared_payments
    where case_id=fixture.id(501) and card_id=fixture.id(401) and route='direct_card' and account_id is null
      and receipt_id is null and notes='tc-133' and operation_id=(fixture.draft(503)->>'id')::uuid)
  and (select count(*)=2 and sum(amount)=133.34 and count(distinct operation_id)=1
    from public.reminder_card_applications where case_id=fixture.id(501) and card_id=fixture.id(401))
  and (select count(*)=2 and sum(amount)=133.34 from public.reminder_fund_allocations where case_id=fixture.id(501))
  and (select count(*)=2 and sum(amount)=133.34 from public.reminder_obligation_applications where case_id=fixture.id(501))
  and (select count(*)=:initial_receipts from public.reminder_payment_receipts),
  'Una aprobación, un aporte de $133.34, un solo abono total y cero recepciones nuevas');
select fixture.assert_true(public.reminder_financial_snapshot(fixture.id(1))->'coverage' @> jsonb_build_array(
  jsonb_build_object('purchase_id',fixture.id(503),'installment_number',1,'received_cents',12021,'card_cents',12021),
  jsonb_build_object('purchase_id',fixture.id(504),'installment_number',1,'received_cents',1313,'card_cents',1313)),
  'Cartera $120.21 y Galvanissa $13.13, ambas cuotas de diciembre');
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.assert_true(fixture.transfer('tc-133')->>'status'='approved'
  and fixture.transfer('tc-133')->>'proposal_id'=fixture.draft(501)->>'proposal_id',
  'Reintento tras perder la respuesta conserva la propuesta y el pago');
reset role;

-- Un cambio en la segunda compra invalida el reparto entero, sin tocar la primera.
set role reminder_dot;
select fixture.transfer('tc-cambio');
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
insert into fixture.drafts values(504,fixture.direct_review('tc-cambio'));
select public.reminder_direct_participant_payment(fixture.id(1),fixture.id(506),fixture.id(501),
  fixture.id(504),fixture.id(502),fixture.id(401),1,'2026-12-23','manual-02');
insert into fixture.drafts values(505,fixture.direct_decide(fixture.draft(504)));
select fixture.assert_true(fixture.draft(505)->>'status'='review_required'
  and fixture.draft(505)->'preview'->>'issue' is not null
  and (select sum(amount)=120.21 from public.reminder_card_applications where purchase_id=fixture.id(503))
  and (select sum(amount)=14.13 from public.reminder_card_applications where purchase_id=fixture.id(504)),
  'Saldo cambiado en la segunda compra impide aplicar la primera');
reset role;

-- Propuesta anterior a la migración con la diferencia real de un centavo.
insert into public.reminder_shared_cases(id,owner_id,title,case_type)
values(fixture.id(601),fixture.id(1),'Compras de Erick','installment');
insert into public.reminder_case_participants(id,owner_id,case_id,name)
values(fixture.id(602),fixture.id(1),fixture.id(601),'Erick');
insert into public.reminder_shared_purchases(id,owner_id,case_id,card_id,description,purchase_date,
  amount,first_opportunity,second_opportunity,installment_count,first_installment_date)
values
  (fixture.id(603),fixture.id(1),fixture.id(601),fixture.id(401),'Compra de cartera','2026-11-20',
    240.42,'2026-12-15','2027-01-15',2,'2026-12-15'),
  (fixture.id(604),fixture.id(1),fixture.id(601),fixture.id(401),'Galvanissa','2026-11-21',
    39.42,'2026-12-15','2027-01-15',3,'2026-12-15'),
  (fixture.id(605),fixture.id(1),fixture.id(601),fixture.id(401),'Otra compra','2026-11-21',
    26.28,'2026-12-15','2027-01-15',2,'2026-12-15');
insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount)
values (fixture.id(1),fixture.id(603),fixture.id(602),240.42),
       (fixture.id(1),fixture.id(604),fixture.id(602),39.42),
       (fixture.id(1),fixture.id(605),fixture.id(602),26.28);

create function fixture.round_target(n integer,amount numeric) returns jsonb language sql as $$
  select jsonb_build_object('case_id',fixture.id(601),'purchase_id',fixture.id(n),
    'participant_id',fixture.id(602),'amount',amount)
$$;
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
insert into fixture.drafts values(601,fixture.transfer('tc-redondeo',
  jsonb_build_array(fixture.round_target(603,120.21),fixture.round_target(604,13.13))));
select fixture.transfer('tc-parcial',jsonb_build_array(fixture.round_target(605,13.13)),13.13);
select fixture.transfer('tc-diferencia',jsonb_build_array(fixture.round_target(605,13.12)),13.12);
reset role;
\ir ../../recordatorios_redondeo.sql
\ir ../../recordatorios_redondeo.sql
create function fixture.round_review(p jsonb,n integer,quota integer) returns jsonb language sql as $$
  select public.reminder_dot_review_rounding((p->>'id')::uuid,(p->>'revision')::integer,p->'preview',fixture.id(n),quota)
$$;
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
insert into fixture.drafts values(602,fixture.direct_review('tc-redondeo'));
select fixture.assert_true(fixture.draft(602)->'preview'->'applications' @>
  '[{"assigned_cents":1314,"amount_cents":1313,"pending_after_cents":1}]','Sin marcar queda un centavo pendiente');
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.expect_error('Dot no concilia','42501',$$select fixture.round_review(fixture.draft(602),604,1)$$);
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(2)::text,false);
select fixture.expect_error('Otro propietario no concilia','42501',$$select fixture.round_review(fixture.draft(602),604,1)$$);
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.expect_error('Más de un centavo','PT409',$$select fixture.round_review(fixture.direct_review('tc-diferencia'),605,1)$$);
select fixture.expect_error('Última cuota','PT409',$$select fixture.round_review(fixture.direct_review('tc-parcial'),605,2)$$);
-- Rechazo anterior a la migración. El reenvío de Dot nunca reabre por sí solo.
insert into fixture.drafts values(610,fixture.direct_decide(fixture.draft(602),'rejected'));
reset role;
\ir ../../recordatorios_dot_reabrir_directos.sql
\ir ../../recordatorios_dot_reabrir_directos.sql
create function fixture.reopen_direct(p jsonb) returns jsonb language sql as $$
  select public.reminder_dot_reopen_direct((p->>'id')::uuid,(p->>'revision')::integer,p->'preview')
$$;
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.assert_true(fixture.transfer('tc-redondeo',
  jsonb_build_array(fixture.round_target(603,120.21),fixture.round_target(604,13.13))) @>
  jsonb_build_object('status','rejected','proposal_id',fixture.draft(610)->>'id'),
  'El reenvío devuelve la misma propuesta rechazada');
select fixture.expect_error('Dot no puede reabrir','42501',$$select fixture.reopen_direct(fixture.draft(610))$$);
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(2)::text,false);
select fixture.expect_error('Otro propietario no puede reabrir','42501',$$select fixture.reopen_direct(fixture.draft(610))$$);
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.expect_error('No se reabre una aprobada','PT409',$$select fixture.reopen_direct(fixture.direct_review('tc-133'))$$);
select fixture.expect_error('No se reabre una pendiente','PT409',$$select fixture.reopen_direct(fixture.direct_review('tc-parcial'))$$);
select fixture.expect_error('Resumen de rechazo alterado','PT409',$$select fixture.reopen_direct(
  jsonb_set(fixture.draft(610),'{preview,card}','"Otra"'))$$);
insert into fixture.drafts values(611,fixture.reopen_direct(fixture.draft(610)));
select fixture.assert_true(fixture.draft(611)->>'id'=fixture.draft(610)->>'id'
  and fixture.draft(611)->>'reference'=fixture.draft(610)->>'reference'
  and fixture.draft(611)->>'amount'='133.34' and fixture.draft(611)->>'revision'='2'
  and fixture.draft(611)->>'status'='pending' and fixture.draft(611)->'reopen_history' @> '[{"status":"rejected","revision":1}]'
  and not exists(select from public.reminder_shared_payments where case_id=fixture.id(601))
  and not exists(select from public.reminder_financial_operations where id=(fixture.draft(611)->>'id')::uuid),
  'Una sola propuesta pendiente, sin movimientos al reabrir');
select fixture.expect_error('El reintento no reabre dos veces','PT409',$$select fixture.reopen_direct(fixture.draft(610))$$);
select fixture.expect_error('La versión rechazada no se puede aprobar','PT409',$$select fixture.direct_decide(fixture.draft(610))$$);
reset role;
select fixture.assert_true((select count(*)=1 and bool_and(reopen_history->0->'preview'=fixture.draft(610)->'preview'
  and reopen_history->0->>'decided_by'=fixture.id(1)::text and reopen_history->0->>'reopened_by'=fixture.id(1)::text
  and reopen_history->0->>'decided_at' is not null and reopen_history->0->>'reopened_at' is not null)
  from reminder_dot_private.direct_proposals where reference='tc-redondeo'),
  'Se conserva el rechazo completo con responsable y fechas');
set role authenticated;
insert into fixture.drafts values(603,fixture.round_review(fixture.draft(611),604,1));
select fixture.assert_true(fixture.draft(603)->>'id'=fixture.draft(602)->>'id'
  and fixture.draft(603)->>'reference'='tc-redondeo' and fixture.draft(603)->>'revision'='3'
  and fixture.draft(603)->>'status'='review_required'
  and fixture.draft(603)->'preview'->'rounding' @>
    '[{"scheduled_cents":1314,"actual_cents":1313,"source_quota":1,"last_quota":3,"last_after_cents":1315}]'
  and fixture.draft(603)->'preview'->'applications' @>
    '[{"assigned_cents":1313,"amount_cents":1313,"pending_after_cents":0,"due_date":"2026-12-15"}]'
  and not exists(select from public.reminder_shared_payments where case_id=fixture.id(601)),
  'Mismo borrador con nueva revisión, sin contabilizar durante la revisión');
select fixture.expect_error('Revisión antigua','PT409',$$select fixture.direct_decide(fixture.draft(602))$$);
insert into fixture.drafts values(604,fixture.direct_decide(fixture.draft(603)));
select fixture.assert_true(fixture.draft(604)=fixture.direct_decide(fixture.draft(603))
  and (select count(*)=1 and sum(amount)=133.34 from public.reminder_shared_payments where case_id=fixture.id(601))
  and (select count(*)=2 and sum(amount)=133.34 from public.reminder_card_applications where case_id=fixture.id(601))
  and (select count(*)=2 and sum(amount)=133.34 from public.reminder_obligation_applications where case_id=fixture.id(601))
  and (select count(*)=:initial_receipts from public.reminder_payment_receipts)
  and (select result#>'{preview,request,rounding}'=fixture.draft(603)->'preview'->'rounding'
    from public.reminder_financial_operations where id=(fixture.draft(604)->>'id')::uuid),
  'Una operación, sin abono ficticio ni duplicación por reintento, con trazabilidad');
select fixture.assert_true(public.reminder_financial_snapshot(fixture.id(1))->'coverage' @> jsonb_build_array(
  jsonb_build_object('purchase_id',fixture.id(604),'installment_number',1,'received_cents',1313,'card_cents',1313,'rounding_cents',-1),
  jsonb_build_object('purchase_id',fixture.id(604),'installment_number',3,'received_cents',0,'card_cents',0,'rounding_cents',1))
  and (select amount=39.42 and first_installment_date='2026-12-15' from public.reminder_shared_purchases where id=fixture.id(604)),
  'Diciembre cubierto, centavo en febrero, total y fechas intactos');
select fixture.direct_decide(fixture.direct_review('tc-parcial'));
select fixture.direct_decide(fixture.direct_review('tc-diferencia'),'rejected');
insert into fixture.drafts values(612,fixture.reopen_direct(fixture.direct_review('tc-diferencia')));
select fixture.assert_true(fixture.draft(612)->'preview'->'applications' @>
  '[{"covered_before_cents":1313,"amount_cents":1},{"installment_number":2,"amount_cents":1311}]',
  'La reapertura recalcula el reparto con el saldo actual');
select fixture.direct_decide(fixture.draft(612),'rejected');
select fixture.expect_error('Revisión vieja tras otro rechazo','PT409',$$select fixture.reopen_direct(fixture.draft(612)||'{"revision":1}')$$);
select fixture.assert_true(not exists(select from public.reminder_financial_operations
  where id=(fixture.direct_review('tc-parcial')->>'id')::uuid and result#>'{preview,request,rounding}' is not null),
  'El pago parcial ordinario no concilia');
reset role;
select fixture.assert_true((select array_agg(public.reminder_obligation_amount(fixture.id(1),fixture.id(601),
  fixture.id(604),fixture.id(602),n) order by n)=array[13.13,13.14,13.15] from generate_series(1,3) n),
  'Importes efectivos para abonos futuros');
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.assert_true(public.reminder_dot_snapshot()#>'{financial,coverage}' @>
  jsonb_build_array(jsonb_build_object('purchase_id',fixture.id(604),'installment_number',3,'rounding_cents',1)),
  'Dot ve el calendario corregido');
reset role;

-- El calendario ajustado se usa también en los pagos siguientes.
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select public.reminder_direct_participant_payment(fixture.id(1),fixture.id(606),fixture.id(601),
  fixture.id(604),fixture.id(602),fixture.id(401),26.29,'2027-02-20','pago siguiente');
select fixture.assert_true((select sum(amount)=39.42 from public.reminder_card_applications where purchase_id=fixture.id(604))
  and (select sum(amount)=39.42 from public.reminder_obligation_applications where purchase_id=fixture.id(604)),
  'Se puede pagar el saldo ajustado sin superar el total de la compra');
reset role;
insert into public.reminder_shared_purchases(id,owner_id,case_id,card_id,description,purchase_date,
  amount,first_opportunity,second_opportunity,installment_count,first_installment_date)
values(fixture.id(607),fixture.id(1),fixture.id(601),fixture.id(401),'Redondeo inverso','2026-11-21',
  26.28,'2026-12-15','2027-01-15',2,'2026-12-15');
insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount)
values(fixture.id(1),fixture.id(607),fixture.id(602),26.28);
create function fixture.manual_round(p_adjustment jsonb) returns jsonb language sql as $$
  select public.reminder_direct_rounding_payment(fixture.id(1),fixture.id(608),fixture.id(601),
    fixture.id(607),fixture.id(602),fixture.id(401),13.15,'2026-12-23','pago real',p_adjustment)
$$;
insert into fixture.drafts values(607,reminder_dot_private.rounding_adjustment(fixture.id(1),
  (fixture.round_target(607,13.15)-'amount')||'{"amount_cents":1315}',1));
select fixture.assert_true(fixture.draft(607) @> '{"delta_cents":1,"last_after_cents":1313}',
  'Centavo adicional en diciembre se descuenta de la última cuota');
set role authenticated;
select fixture.expect_error('Importe revisado alterado','23503',$$select fixture.manual_round(
  jsonb_set(fixture.draft(607),'{last_after_cents}','1312'))$$);
insert into fixture.drafts values(608,fixture.manual_round(fixture.draft(607)));
select fixture.assert_true(fixture.manual_round(fixture.draft(607))=fixture.draft(608)
  and (select count(*)=1 and sum(amount)=13.15 from public.reminder_card_applications where purchase_id=fixture.id(607)),
  'Confirmación manual y reintento idéntico con un solo abono');
reset role;
select fixture.assert_true(reminder_dot_private.rounding_adjustment(fixture.id(1),
  (fixture.round_target(607,13.12)-'amount')||'{"amount_cents":1312}',2) is null,
  'Una última cuota pendiente requiere revisión');

-- Los controles de duplicados se recalculan y vuelven a exigirse al aprobar.
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
insert into fixture.drafts values(613,fixture.reopen_direct(fixture.direct_review('ficticio-03')));
select fixture.assert_true(jsonb_array_length(fixture.draft(613)->'preview'->'duplicates')>0,
  'Las coincidencias por fecha y monto siguen visibles');
select fixture.expect_error('Reabrir no exonera la revisión de duplicados','PT409',$$
  select fixture.direct_decide(fixture.draft(613))$$);
select fixture.direct_decide(fixture.draft(613),'rejected');
select public.reminder_direct_participant_payment(fixture.id(1),fixture.id(614),fixture.id(601),
  fixture.id(607),fixture.id(602),fixture.id(401),1,'2026-12-23','TC-DIFERENCIA');
select fixture.expect_error('Referencia ya aplicada manualmente','PT409',$$
  select fixture.reopen_direct(fixture.direct_review('tc-diferencia'))$$);
select fixture.assert_true(fixture.direct_review('tc-diferencia')->>'status'='rejected'
  and jsonb_array_length(fixture.direct_review('tc-diferencia')->'reopen_history')=1,
  'El bloqueo conserva el rechazo y el historial');
reset role;
-- Una clave financiera existente impide reabrir incluso sin vínculo de pago.
insert into public.reminder_financial_operations(owner_id,id,operation_type,request_hash)
values(fixture.id(1),(fixture.draft(613)->>'id')::uuid,'card_payment','operacion-ficticia');
set role authenticated;
select fixture.expect_error('Clave de operación ya utilizada','PT409',$$
  select fixture.reopen_direct(fixture.direct_review('ficticio-03'))$$);
reset role;
