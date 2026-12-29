\set ON_ERROR_STOP on
do $$ begin
 if current_database()<>'recordatorios_validation' or current_user<>'fixture_admin' or inet_server_addr() is not null
   or current_setting('listen_addresses')<>'' or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data'
 then raise exception 'Se requiere el clúster descartable de Recordatorios.'; end if;
end $$;

create temp table original_purchases as select * from public.reminder_shared_purchases;
\ir ../recordatorios_oportunidades.sql
\ir ../recordatorios_oportunidades.sql
select fixture.assert_true(not exists(
 select 1 from original_purchases old join public.reminder_shared_purchases p using(id)
 where p.opportunities is not null or p.calendar_version<>0 or
   to_jsonb(old)<>to_jsonb(p)-array['opportunities','estimated_cut_date','estimated_due_date','calendar_version']
), 'Se conservan las compras originales y sus fechas al repetir la migración');
select fixture.assert_true(not has_function_privilege('anon','public.reminder_preview_opportunities(date,uuid,date,date,uuid)','execute')
 and not has_table_privilege('authenticated','public.reminder_opportunity_changes','INSERT,UPDATE,DELETE'),
 'Vista previa restringida y auditoría de solo lectura');

create function fixture.shared_input() returns jsonb language sql as $$
 select jsonb_build_object('title','Individual','notes','','participantNames',jsonb_build_array('Ana'),
   'purchase',jsonb_build_object('description','Compra individual','purchaseDate','2027-01-07','amount',100,
   'cardId',fixture.id(21),'calendar',public.reminder_preview_opportunities('2027-01-07',fixture.id(21))))
$$;
create function fixture.individual_target() returns jsonb language sql as $$
 select jsonb_build_array(jsonb_build_object('case_id',p.case_id,'purchase_id',p.id,'participant_id',s.participant_id,'amount',40))
 from public.reminder_shared_purchases p join public.reminder_purchase_shares s on s.purchase_id=p.id
 join public.reminder_shared_cases c on c.id=p.case_id where c.title='Individual'
$$;
create function fixture.edit_individual(changes jsonb) returns jsonb language sql as $$
 select public.reminder_manage_setup(fixture.id(1),'update_purchase',jsonb_build_object('caseId',p.case_id,'id',p.id,
   'purchase', (fixture.shared_input()->'purchase')||'{"calendarVersion":0,"calendar":{"dates":["2027-02-10","2027-03-02"],"cutDate":"2027-02-06","dueDate":"2027-03-02","manualDates":true}}'::jsonb||changes))
 from public.reminder_shared_purchases p join public.reminder_shared_cases c on c.id=p.case_id where c.title='Individual'
$$;
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select public.reminder_manage_setup(fixture.id(1),'update_card','{"name":"A","bank":"A","cutDay":6,"dueDay":2}'::jsonb||jsonb_build_object('id',fixture.id(21)));
select fixture.assert_true(public.reminder_preview_opportunities('2027-01-07',fixture.id(21))=
 '{"dates":["2027-01-15","2027-01-30","2027-02-15","2027-02-28"],"cutDate":"2027-02-06","dueDate":"2027-03-02","protected":false}',
 'Ejemplo de Erick: cuatro oportunidades y un único ciclo');
select fixture.assert_true(public.reminder_preview_opportunities('2027-01-06',fixture.id(21))->'dates'='["2027-01-15","2027-01-30"]',
 'Compra en el día de corte');
select fixture.assert_true(public.reminder_preview_opportunities('2027-01-30',fixture.id(21))->'dates'='["2027-02-15","2027-02-28"]'
 and public.reminder_preview_opportunities('2028-01-15',fixture.id(21))->'dates'='["2028-01-30","2028-02-15","2028-02-29"]',
 'Se excluye el día de compra y se ajusta febrero bisiesto');
select fixture.assert_true(public.reminder_preview_opportunities('2026-12-31',null)->'dates'='["2027-01-15","2027-01-30"]',
 'Sin tarjeta: dos sugerencias al cambiar de año');
select fixture.assert_true(public.reminder_preview_opportunities('2027-01-15',fixture.id(21),'2027-01-16','2027-01-20')->'dates'='["2027-01-20"]'
 and public.reminder_preview_opportunities('2027-01-15',fixture.id(21),'2027-01-16','2027-01-30')->'dates'='["2027-01-30"]',
 'Sin quincena se usa el límite. Si coincide se incluye una sola vez');
select fixture.assert_true(jsonb_array_length(public.reminder_preview_opportunities('2027-01-01',fixture.id(21),'2027-03-06','2027-04-02')->'dates')=6,
 'Las fechas corregidas no tienen un tope de cuatro oportunidades');
select fixture.expect_error('Tarjeta ajena','42501',$$select public.reminder_preview_opportunities('2027-01-01',fixture.id(22))$$);
select fixture.expect_error('Ciclo inválido','22023',$$select public.reminder_preview_opportunities('2027-01-01',fixture.id(21),'2027-01-10','2027-01-10')$$);

select fixture.expect_error('Sin responsables','22023',$$select public.reminder_manage_setup(fixture.id(1),'create_case',fixture.shared_input()||'{"participantNames":[]}')$$);
select fixture.expect_error('Nombres repetidos','22023',$$select public.reminder_manage_setup(fixture.id(1),'create_case',fixture.shared_input()||'{"participantNames":["Ana"," ana "]}')$$);
select public.reminder_manage_setup(fixture.id(1),'create_case',fixture.shared_input());
select fixture.assert_true((select count(*)=1 and sum(s.amount)=100 from public.reminder_purchase_shares s
 join public.reminder_shared_purchases p on p.id=s.purchase_id where p.description='Compra individual'
 and cardinality(p.opportunities)=4 and p.first_opportunity is null and p.second_opportunity is null),
 'Un responsable, 100 % y una sola deuda');
select fixture.expect_error('Último responsable','22023',$$select public.reminder_manage_setup(fixture.id(1),'delete_participant',
 jsonb_build_object('id',(select id from public.reminder_case_participants where name='Ana' and case_id=(select id from public.reminder_shared_cases where title='Individual'))))$$);
select public.reminder_manage_setup(fixture.id(1),'create_case',fixture.shared_input()||'{"title":"Grupo","participantNames":["Ana","Luis","Yo"]}');
select fixture.assert_true((select count(*)=3 and sum(s.amount)=100.02 from public.reminder_purchase_shares s
 join public.reminder_shared_purchases p on p.id=s.purchase_id join public.reminder_shared_cases c on c.id=p.case_id where c.title='Grupo'),
 'Se mantiene el reparto grupal y el redondeo original');
select public.reminder_manage_setup(fixture.id(1),'add_purchase',jsonb_build_object('caseId',(select id from public.reminder_shared_cases where title='Grupo'),
 'purchase','{"description":"Sin tarjeta","purchaseDate":"2027-01-07","amount":30,"calendar":{"dates":[],"cutDate":null,"dueDate":null,"manualDates":true}}'::jsonb));
select fixture.assert_true((select opportunities=array[]::date[] from public.reminder_shared_purchases where description='Sin tarjeta'),
 'Se conserva la lista vacía sin tarjeta');
select fixture.expect_error('Rechazo de fechas repetidas','22023',$$select public.reminder_manage_setup(fixture.id(1),'create_case',
 jsonb_set(fixture.shared_input(),'{purchase,calendar}', '{"dates":["2027-01-30","2027-01-30"],"cutDate":"2027-02-06","dueDate":"2027-03-02","manualDates":true}'))$$);
select fixture.expect_error('Rechazo de fecha fuera del ciclo','22023',$$select public.reminder_manage_setup(fixture.id(1),'create_case',
 jsonb_set(fixture.shared_input(),'{purchase,calendar}', '{"dates":["2027-03-03"],"cutDate":"2027-02-06","dueDate":"2027-03-02","manualDates":true}'))$$);
select fixture.expect_error('Una pestaña vieja no reemplaza el calendario','PT409',$$select public.reminder_manage_setup(fixture.id(1),'update_purchase',
 jsonb_build_object('caseId',case_id,'id',id,'purchase',(fixture.shared_input()->'purchase')-'calendar'||'{"firstOpportunity":"2027-01-15","secondOpportunity":"2027-01-30"}'::jsonb))
 from public.reminder_shared_purchases where case_id=(select id from public.reminder_shared_cases where title='Individual')$$);

select fixture.confirm_receipt(4010,40,fixture.individual_target(),fixture.preview_receipt(40,fixture.individual_target()));
select fixture.assert_true((select count(*)=1 and sum(amount)=40 and max(installment_number)=1 from public.reminder_obligation_applications where operation_id=fixture.id(4010))
 and not exists(select 1 from public.reminder_card_applications where operation_id=fixture.id(4010)), 'Aporte de 40 sobre 100 sin abono a TC');
select fixture.expect_error('Importe protegido','23503',$$select fixture.edit_individual('{"amount":101}')$$);
select fixture.expect_error('Compra protegida','23503',$$select fixture.edit_individual('{"purchaseDate":"2027-01-08"}')$$);
select fixture.expect_error('No cambiar el ciclo bancario protegido','23503',$$select fixture.edit_individual(
 '{"calendar":{"dates":["2027-02-10"],"cutDate":"2027-02-06","dueDate":"2027-03-03","manualBankDates":true,"manualDates":true}}')$$);
select fixture.expect_error('No mezclar descripción con oportunidades protegidas','23503',$$select fixture.edit_individual('{"description":"Otra"}')$$);
select fixture.edit_individual('{}');
select fixture.expect_error('Edición desactualizada','PT409',$$select fixture.edit_individual('{}')$$);
select fixture.assert_true((select count(*)=1 from public.reminder_opportunity_changes where owner_id=fixture.id(1)
 and cardinality(previous_dates)=4 and new_dates=array['2027-02-10','2027-03-02']::date[])
 and (fixture.preview_receipt(40,fixture.individual_target())->'applications'->0->>'pending_after_cents')='2000',
 'Auditoría y saldo previo de 60 intacto tras editar fechas');
select public.reminder_manage_setup(fixture.id(1),'update_card','{"name":"A","bank":"A","cutDay":30,"dueDay":31}'::jsonb||jsonb_build_object('id',fixture.id(21)));
select fixture.assert_true(public.reminder_preview_opportunities('2027-02-27',fixture.id(21))->>'dueDate'='2027-03-31'
 and (select estimated_due_date='2027-03-02' from public.reminder_shared_purchases where case_id=(select id from public.reminder_shared_cases where title='Individual')),
 'Se corrige la coincidencia de febrero sin cambiar el ciclo guardado');
select public.reminder_manage_setup(fixture.id(1),'create_case',jsonb_build_object(
 'title','Tasa cero individual','notes','','caseType','installment','participantNames',jsonb_build_array('Yo'),
 'participantAmounts',jsonb_build_array(100),'purchase',jsonb_build_object('description','Plan','purchaseDate','2027-01-07',
 'amount',100,'cardId',fixture.id(21),'installmentCount',3,'firstInstallmentDate','2027-01-31',
 'firstOpportunity','2027-01-31','secondOpportunity','2027-02-15')));
select fixture.assert_true((select opportunities is null and installment_count=3 and first_installment_date='2027-01-31'
 and first_opportunity='2027-01-31' and second_opportunity='2027-02-15' from public.reminder_shared_purchases where description='Plan'),
 'Tasa cero mantiene su calendario original con un responsable');
select public.reminder_manage_setup(fixture.id(1),'update_purchase',jsonb_build_object(
 'caseId',fixture.id(2602),'id',fixture.id(2702),'purchase',jsonb_build_object('description','Compra B','amount',100,
 'purchaseDate','2020-01-10','cardId',fixture.id(21),'calendarVersion',0)));
select fixture.assert_true((select opportunities is null and first_opportunity='2020-01-15' and second_opportunity='2020-01-30'
 from public.reminder_shared_purchases where id=fixture.id(2702)), 'Editar sin cambiar fechas conserva el formato heredado');
select public.reminder_manage_setup(fixture.id(1),'update_purchase',jsonb_build_object(
 'caseId',fixture.id(2602),'id',fixture.id(2702),'purchase',jsonb_build_object('description','Compra B','amount',100,
 'purchaseDate','2020-01-10','cardId',fixture.id(21),'calendarVersion',0,
 'calendar',public.reminder_preview_opportunities('2020-01-10',fixture.id(21))||'{"dates":["2020-01-17"],"manualDates":true}'::jsonb)));
select fixture.assert_true((select opportunities=array['2020-01-17']::date[] and first_opportunity='2020-01-15'
 and second_opportunity='2020-01-30' and first_installment_date='2020-01-15' from public.reminder_shared_purchases where id=fixture.id(2702))
 and (select previous_dates=array['2020-01-15','2020-01-30']::date[] from public.reminder_opportunity_changes where purchase_id=fixture.id(2702)),
 'Edición de compra heredada conserva columnas originales y registra el cambio');
select fixture.expect_error('Una vista previa antigua exige revisar el nuevo ciclo','PT409',
 $$select public.reminder_manage_setup(fixture.id(1),'create_case',jsonb_set(fixture.shared_input(),'{purchase,calendar}',
 '{"dates":["2027-01-15","2027-01-30","2027-02-15","2027-02-28"],"cutDate":"2027-02-06","dueDate":"2027-03-02"}'))$$);
select public.reminder_manage_setup(fixture.id(1),'create_case',jsonb_set(fixture.shared_input()||'{"title":"Ciclo corregido"}',
 '{purchase,calendar}',public.reminder_preview_opportunities('2027-01-07',fixture.id(21),'2027-02-06','2027-03-02')||'{"manualBankDates":true}'));
select fixture.assert_true((select cardinality(opportunities)=4 and estimated_cut_date='2027-02-06' and estimated_due_date='2027-03-02'
 from public.reminder_shared_purchases where case_id=(select id from public.reminder_shared_cases where title='Ciclo corregido')),
 'Guardar una corrección bancaria explícita conserva la propuesta revisada');
select set_config('request.jwt.claim.sub',fixture.id(2)::text,false);
select fixture.assert_true(not exists(select 1 from public.reminder_opportunity_changes),'Otro propietario no accede a la auditoría');
reset role;
