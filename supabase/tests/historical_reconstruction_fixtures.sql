\set ON_ERROR_STOP on
do $$
begin
  if current_database() <> 'recordatorios_validation' or current_user <> 'fixture_admin'
    or inet_server_addr() is not null or current_setting('listen_addresses') <> ''
    or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then
    raise exception 'La reconstrucción de prueba requiere el clúster descartable.';
  end if;
end $$;

create table fixture.historical_cases (id uuid primary key);
create table fixture.historical_purchase_order (purchase_id uuid primary key, position integer not null);

insert into public.reminder_credit_cards (id, owner_id, name, cut_day, due_day)
values (fixture.id(23), fixture.id(1), 'Segunda tarjeta ficticia A', 10, 20);
insert into public.reminder_shared_cases (id, owner_id, title, case_type) values
  (fixture.id(1001), fixture.id(1), 'Reconstrucción parcial y empate', 'installment'),
  (fixture.id(1002), fixture.id(2), 'Reconstrucción excedentes', 'installment'),
  (fixture.id(1003), fixture.id(1), 'Reconstrucción centavos', 'installment'),
  (fixture.id(1004), fixture.id(2), 'Reconstrucción compartida', 'shared');
insert into fixture.historical_cases values (fixture.id(1001)), (fixture.id(1002)), (fixture.id(1003)), (fixture.id(1004));

insert into public.reminder_case_participants (id, owner_id, case_id, name, display_order) values
  (fixture.id(1101), fixture.id(1), fixture.id(1001), 'Ana ficticia', 0),
  (fixture.id(1102), fixture.id(2), fixture.id(1002), 'Vicente ficticio', 0),
  (fixture.id(1103), fixture.id(1), fixture.id(1003), 'Responsable centavos A', 0),
  (fixture.id(1104), fixture.id(1), fixture.id(1003), 'Responsable centavos B', 1),
  (fixture.id(1105), fixture.id(2), fixture.id(1004), 'Responsable compartida A', 0),
  (fixture.id(1106), fixture.id(2), fixture.id(1004), 'Responsable compartida B', 1);

insert into public.reminder_shared_purchases
  (id, owner_id, case_id, card_id, description, purchase_date, amount, first_opportunity, second_opportunity, installment_count, first_installment_date)
values
  (fixture.id(1201), fixture.id(1), fixture.id(1001), fixture.id(21), 'A', '2020-01-04', 100, '2020-01-15', '2020-02-15', 2, '2020-01-15'),
  (fixture.id(1202), fixture.id(1), fixture.id(1001), fixture.id(21), 'B', '2020-01-04', 40, '2020-01-15', '2020-02-15', 1, '2020-01-15'),
  (fixture.id(1203), fixture.id(1), fixture.id(1001), fixture.id(23), 'C', '2020-01-03', 30, '2020-02-15', '2020-03-15', 1, '2020-02-15'),
  (fixture.id(1211), fixture.id(2), fixture.id(1002), fixture.id(22), 'Excedente', '2020-01-01', 60, '2020-01-15', '2020-02-15', 1, '2020-01-15'),
  (fixture.id(1221), fixture.id(1), fixture.id(1003), fixture.id(21), 'Centavos', '2020-01-01', 0.02, '2020-01-31', '2020-02-29', 2, '2020-01-31'),
  (fixture.id(1231), fixture.id(2), fixture.id(1004), fixture.id(22), 'Compartida', '2020-01-01', 100, '2020-01-15', '2020-01-30', 1, '2020-01-15');
-- Orden de entrada observado en esta fotografía ficticia, incluso cuando la fecha de compra coincide.
insert into fixture.historical_purchase_order values
  (fixture.id(1202), 1), (fixture.id(1201), 2), (fixture.id(1203), 3),
  (fixture.id(1211), 1), (fixture.id(1221), 1), (fixture.id(1231), 1);

insert into public.reminder_purchase_shares (owner_id, purchase_id, participant_id, amount) values
  (fixture.id(1), fixture.id(1201), fixture.id(1101), 100),
  (fixture.id(1), fixture.id(1202), fixture.id(1101), 40),
  (fixture.id(1), fixture.id(1203), fixture.id(1101), 30),
  (fixture.id(2), fixture.id(1211), fixture.id(1102), 60),
  (fixture.id(1), fixture.id(1221), fixture.id(1103), 0.01),
  (fixture.id(1), fixture.id(1221), fixture.id(1104), 0.01),
  (fixture.id(2), fixture.id(1231), fixture.id(1105), 50),
  (fixture.id(2), fixture.id(1231), fixture.id(1106), 50);

insert into public.reminder_shared_payments (id, owner_id, case_id, participant_id, amount, paid_at, account_id) values
  (fixture.id(1301), fixture.id(1), fixture.id(1001), fixture.id(1101), 60, '2020-01-10', fixture.id(11)),
  (fixture.id(1302), fixture.id(1), fixture.id(1001), fixture.id(1101), 75, '2020-01-15', fixture.id(11)),
  (fixture.id(1311), fixture.id(2), fixture.id(1002), fixture.id(1102), 100, '2020-01-15', fixture.id(12)),
  (fixture.id(1321), fixture.id(1), fixture.id(1003), fixture.id(1103), 0.01, '2020-01-15', fixture.id(11)),
  (fixture.id(1322), fixture.id(1), fixture.id(1003), fixture.id(1104), 0.01, '2020-01-15', fixture.id(11)),
  (fixture.id(1331), fixture.id(2), fixture.id(1004), fixture.id(1105), 70, '2020-01-15', fixture.id(12)),
  (fixture.id(1332), fixture.id(2), fixture.id(1004), fixture.id(1106), 20, '2020-01-15', fixture.id(12));
insert into public.reminder_fund_allocations (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, account_id) values
  (fixture.id(1401), fixture.id(1), fixture.id(1001), fixture.id(1301), 60, '2020-01-15', 'card', fixture.id(21), null),
  (fixture.id(1402), fixture.id(1), fixture.id(1001), fixture.id(1302), 20, '2020-01-16', 'card', fixture.id(21), null),
  (fixture.id(1403), fixture.id(1), fixture.id(1001), fixture.id(1302), 30, '2020-01-16', 'card', fixture.id(23), null),
  (fixture.id(1411), fixture.id(2), fixture.id(1002), fixture.id(1311), 80, '2020-01-16', 'card', fixture.id(22), null),
  (fixture.id(1421), fixture.id(1), fixture.id(1003), fixture.id(1321), 0.01, '2020-01-16', 'card', fixture.id(21), null),
  (fixture.id(1422), fixture.id(1), fixture.id(1003), fixture.id(1322), 0.01, '2020-01-16', 'card', fixture.id(21), null),
  (fixture.id(1431), fixture.id(2), fixture.id(1004), fixture.id(1331), 30, '2020-01-16', 'card', fixture.id(22), null),
  (fixture.id(1432), fixture.id(2), fixture.id(1004), fixture.id(1332), 5, '2020-01-16', 'savings', null, fixture.id(12));
