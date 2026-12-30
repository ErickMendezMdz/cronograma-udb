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
