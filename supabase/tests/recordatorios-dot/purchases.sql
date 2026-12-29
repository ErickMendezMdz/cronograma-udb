\set ON_ERROR_STOP on
-- El guion de base comprueba que el clúster sea descartable y esté vacío.
\ir ../recordatorios_aportes_distribuidos_test.sql
create role authenticator nologin;
create role service_role nologin;
create role supabase_auth_admin nologin;
alter table auth.users add column email text;
create function auth.jwt() returns jsonb language sql stable as $$select '{}'::jsonb$$;
\ir ../../recordatorios_crear_aporte.sql
\ir ../../recordatorios_editar_eliminar_aporte.sql
\ir ../../recordatorios_destinos_fondos.sql
\ir ../../recordatorios_recepciones.sql
\ir ../../recordatorios_distribuciones.sql
\ir ../../recordatorios_abonos_reversiones.sql
\ir ../../recordatorios_lecturas_financieras.sql
\ir ../../recordatorios_transicion.sql
\ir ../../recordatorios_dot.sql
\ir ../../spotify_family.sql
\ir ../../pretty_salon.sql
\ir ../../pretty_salon_settlements.sql
\ir ../../pretty_salon_dot.sql
\ir ../../pretty_salon_dot_estado.sql
\ir ../../recordatorios_dot_spotify.sql
\ir ../../recordatorios_oportunidades.sql
insert into auth.users(id) values(fixture.id(3)),(fixture.id(4));
insert into reminder_dot_private.identities(dot_id,owner_id) values(fixture.id(3),fixture.id(1)),(fixture.id(4),fixture.id(2));
update public.reminder_credit_cards set cut_day=6,due_day=2 where id=fixture.id(21);
create temp table existing_permissions as select oid,has_function_privilege('reminder_dot',oid,'execute') as allowed
  from pg_proc where pronamespace='public'::regnamespace;
\ir ../../recordatorios_dot_compras.sql
\ir ../../recordatorios_dot_compras.sql
select fixture.assert_true(not exists(select from existing_permissions where allowed<>has_function_privilege('reminder_dot',oid,'execute'))
  and not has_table_privilege('reminder_dot','public.reminder_shared_purchases','select,insert,update,delete')
  and not has_table_privilege('authenticated','reminder_dot_private.purchase_proposals','select,insert,update,delete')
  and not has_function_privilege('reminder_dot','public.reminder_manage_setup(uuid,text,jsonb)','execute'),
  'Los permisos existentes se conservan y no hay escritura directa');
grant usage on schema fixture to reminder_dot;
create function fixture.purchase_request() returns jsonb language sql as $$
 select jsonb_build_object('caseType','shared','title','Individual','participantNames',jsonb_build_array('Ana'),
   'description','Compra ficticia','purchaseDate','2027-01-07','amount',100,'cardId',fixture.id(21))
$$;
create function fixture.decide(p jsonb,decision text default 'approved',distinct_purchase boolean default false)
returns jsonb language sql as $$
 select public.reminder_dot_purchase_decide((p->>'id')::uuid,(p->>'revision')::integer,p->'preview',decision,distinct_purchase)
$$;
create table fixture.drafts(n integer primary key, proposal jsonb);
grant select,insert on fixture.drafts to authenticated,reminder_dot;
create function fixture.draft(n integer) returns jsonb language sql as $$select proposal from fixture.drafts where drafts.n=$1$$;
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.assert_true(public.reminder_dot_purchase_catalog() is null,'Permiso nuevo inactivo por defecto');
select fixture.expect_error('No se puede proponer antes de habilitar','42501',
 $$ select public.reminder_dot_purchase_submit(fixture.id(101),fixture.purchase_request()) $$);
reset role;
insert into reminder_dot_private.purchase_permissions(dot_id,active) values(fixture.id(3),true),(fixture.id(4),true);
set role reminder_dot;
select fixture.assert_true(public.reminder_dot_purchase_catalog()->'cards'->0->>'id'=fixture.id(21)::text
  and jsonb_array_length(public.reminder_dot_purchase_catalog()->'cards')=1,'Solo tarjetas propias');
select fixture.expect_error('Tarjeta ajena','42501',$$select public.reminder_dot_purchase_submit(fixture.id(101),
  fixture.purchase_request()||jsonb_build_object('cardId',fixture.id(22)))$$);
select fixture.expect_error('Caso ajeno','42501',$$select public.reminder_dot_purchase_submit(fixture.id(101),
  (fixture.purchase_request()-array['title','participantNames'])||jsonb_build_object('caseId',fixture.id(33)))$$);
select fixture.expect_error('Campos de autorización falsos','22023',$$select public.reminder_dot_purchase_submit(fixture.id(101),
  fixture.purchase_request()||'{"approved":true}')$$);
select fixture.expect_error('Importe con fracción de centavo','22023',$$select public.reminder_dot_purchase_submit(fixture.id(101),
  fixture.purchase_request()||'{"amount":100.001}')$$);
select fixture.expect_error('Caso sin responsables','22023',$$select public.reminder_dot_purchase_submit(fixture.id(101),
  fixture.purchase_request()||'{"participantNames":[]}')$$);
insert into fixture.drafts values(1,public.reminder_dot_purchase_submit(fixture.id(101),fixture.purchase_request()));
select fixture.assert_true(fixture.draft(1)=public.reminder_dot_purchase_submit(fixture.id(101),fixture.purchase_request())
  and fixture.draft(1)->'preview'->'purchase'->'calendar'->'dates'='["2027-01-15","2027-01-30","2027-02-15","2027-02-28"]',
  'Borrador individual con cuatro oportunidades y reintento');
select fixture.expect_error('Clave reutilizada','PT409',$$select public.reminder_dot_purchase_submit(fixture.id(101),
  fixture.purchase_request()||'{"amount":90}')$$);
insert into fixture.drafts values(2,public.reminder_dot_purchase_submit(fixture.id(101),fixture.purchase_request()||'{"amount":90}',1));
select fixture.assert_true(fixture.draft(2)->>'revision'='2' and fixture.draft(2)=public.reminder_dot_purchase_submit(
  fixture.id(101),fixture.purchase_request()||'{"amount":90}',1),'Corrección y reintento de la misma revisión');
select fixture.expect_error('Dot no puede confirmar','42501',$$select fixture.decide(fixture.draft(2))$$);
select fixture.expect_error('Dot no puede escribir en tablas','42501',$$delete from public.reminder_shared_purchases$$);
select fixture.expect_error('Dot no puede usar el alta manual','42501',$$select public.reminder_manage_setup(fixture.id(1),'create_case','{}')$$);
select fixture.expect_error('Dot no puede listar como propietario','42501',$$select public.reminder_dot_purchase_list()$$);
select set_config('request.jwt.claim.sub',fixture.id(4)::text,false);
select fixture.assert_true(public.reminder_dot_purchase_result((fixture.draft(2)->>'id')::uuid) is null,'Otro Dot no puede ver la propuesta');
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(2)::text,false);
select fixture.expect_error('Otro propietario no aprueba','42501',$$select fixture.decide(fixture.draft(2))$$);
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.assert_true(not exists(select 1 from public.reminder_shared_cases where title='Individual'),'El borrador no crea deudas');
select fixture.expect_error('Revisión anterior','PT409',$$select fixture.decide(fixture.draft(1))$$);
select fixture.expect_error('Resumen alterado','PT409',$$select fixture.decide(jsonb_set(fixture.draft(2),'{preview,title}','"Falso"'))$$);
insert into fixture.drafts values(3,fixture.decide(fixture.draft(2)));
select fixture.assert_true(fixture.draft(3)->>'state'='verified' and fixture.decide(fixture.draft(2))=fixture.draft(3)
  and (select count(*)=1 and sum(s.amount)=90 from public.reminder_purchase_shares s
  where purchase_id=(fixture.draft(3)->>'purchaseId')::uuid),'Confirmación única y verificación del 100 %');
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.assert_true(public.reminder_dot_purchase_result((fixture.draft(3)->>'id')::uuid)->>'state'='verified','Dot comprueba el registro vigente');
insert into fixture.drafts values(4,public.reminder_dot_purchase_submit(fixture.id(102),
  (fixture.purchase_request()-array['title','participantNames'])||jsonb_build_object('caseId',fixture.draft(3)->>'caseId','amount',90)));
select fixture.assert_true(jsonb_array_length(fixture.draft(4)->'preview'->'duplicates')=1,'Coincidencia con compra existente');
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.expect_error('Duplicado sin revisión','PT409',$$select fixture.decide(fixture.draft(4))$$);
select fixture.assert_true(fixture.decide(fixture.draft(4),'rejected')->>'status'='rejected','Rechazo sin compra');
select fixture.expect_error('Rechazo definitivo','PT409',$$select fixture.decide(fixture.draft(4),'approved',true)$$);
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
insert into fixture.drafts values(5,public.reminder_dot_purchase_submit(fixture.id(103),
  fixture.purchase_request()||'{"title":"Grupo","participantNames":["Ana","Luis"],"cardId":null,"amount":31.01}'));
insert into fixture.drafts values(6,public.reminder_dot_purchase_submit(fixture.id(104),
  fixture.purchase_request()||'{"title":"Plan","caseType":"installment","participantNames":["Ana","Luis"],"installmentCount":3,"firstInstallmentDate":"2027-01-31","participantAmounts":[40,60]}'));
select fixture.expect_error('Reparto incompleto de tasa cero','22023',$$select public.reminder_dot_purchase_submit(fixture.id(105),
  fixture.draft(6)->'request'||'{"participantAmounts":[40,59]}')$$);
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
insert into fixture.drafts values(7,fixture.decide(fixture.draft(5))),(8,fixture.decide(fixture.draft(6)));
select fixture.assert_true((select count(*)=2 and sum(amount)=31.02 from public.reminder_purchase_shares where purchase_id=(fixture.draft(7)->>'purchaseId')::uuid)
 and (select installment_count=3 and first_installment_date='2027-01-31' and opportunities is null from public.reminder_shared_purchases
  where id=(fixture.draft(8)->>'purchaseId')::uuid),'Grupo, redondeo, sin tarjeta y tasa cero');
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
insert into fixture.drafts values(9,public.reminder_dot_purchase_submit(fixture.id(106),
  (fixture.purchase_request()-array['title','participantNames'])||jsonb_build_object('caseId',fixture.draft(7)->>'caseId','amount',25)));
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select public.reminder_manage_setup(fixture.id(1),'update_participant',jsonb_build_object('id',
 (select id from public.reminder_case_participants where case_id=(fixture.draft(7)->>'caseId')::uuid and name='Ana'),'name','Ana nueva'));
insert into fixture.drafts values(10,fixture.decide(fixture.draft(9)));
select fixture.assert_true(fixture.draft(10)->>'status'='review_required' and fixture.draft(10)->>'revision'='2'
 and fixture.draft(10)->'preview'->'participants'->0->>'name'='Ana nueva','Responsable modificado exige otra confirmación');
select fixture.assert_true(fixture.decide(fixture.draft(10))->>'state'='verified','Agregar compra a un caso existente');
select public.reminder_manage_setup(fixture.id(1),'update_purchase',jsonb_build_object('caseId',fixture.draft(3)->>'caseId','id',fixture.draft(3)->>'purchaseId',
 'purchase',fixture.draft(3)->'preview'->'purchase'||'{"description":"Corregida","calendarVersion":0}'));
select fixture.assert_true(fixture.decide(fixture.draft(2))->>'state'='modified','Verificación detecta edición manual');
select public.reminder_manage_setup(fixture.id(1),'delete_case',jsonb_build_object('id',fixture.draft(3)->>'caseId'));
select fixture.assert_true(fixture.decide(fixture.draft(2))->>'state'='deleted','Reintento no recrea una compra eliminada');
reset role;
create function fixture.fail_after_insert() returns trigger language plpgsql as $$
begin
  if new.status='approved' and new.request->>'title'='Concurrente' then
    raise exception 'Fallo ficticio tras insertar caso y compra';
  end if;
  return new;
end $$;
create trigger fail_after_insert before update on reminder_dot_private.purchase_proposals
  for each row execute function fixture.fail_after_insert();
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
insert into fixture.drafts values(11,public.reminder_dot_purchase_submit(fixture.id(107),
  fixture.purchase_request()||'{"title":"Concurrente","description":"Concurrente","amount":1.01,"cardId":null}'));
insert into fixture.drafts values(12,public.reminder_dot_purchase_submit(fixture.id(108),
  fixture.purchase_request()||'{"title":"Tarjeta modificada","amount":12.01}'));
insert into fixture.drafts values(13,public.reminder_dot_purchase_submit(fixture.id(109),
  ((fixture.draft(6)->'request')-array['title','participantNames'])||jsonb_build_object(
    'caseId',fixture.draft(8)->>'caseId','amount',42,'participantAmounts',
    (select jsonb_object_agg(p->>'id',21) from jsonb_array_elements(public.reminder_dot_purchase_catalog()->'cases') c
      cross join lateral jsonb_array_elements(c->'participants') p where c->>'id'=fixture.draft(8)->>'caseId'))));
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select fixture.assert_true(fixture.decide(fixture.draft(13))->>'state'='verified','Tasa cero en caso existente con reparto por identificador');
select fixture.expect_error('Fallo intermedio','P0001',$$select fixture.decide(fixture.draft(11))$$);
select fixture.assert_true(not exists(select from public.reminder_shared_cases where title='Concurrente')
  and not exists(select from public.reminder_shared_purchases where description='Concurrente')
  and public.reminder_dot_purchase_result((fixture.draft(11)->>'id')::uuid)->>'status'='pending',
  'Rollback completo del caso y la compra');
select public.reminder_manage_setup(fixture.id(1),'update_card',jsonb_build_object('id',fixture.id(21),'name','Tarjeta ficticia A','bank','','cutDay',7,'dueDay',2));
select fixture.assert_true(fixture.decide(fixture.draft(12))->>'status'='review_required'
  and not exists(select from public.reminder_shared_cases where title='Tarjeta modificada'),'Cambio de ciclo exige revisar antes de crear');
reset role;
drop trigger fail_after_insert on reminder_dot_private.purchase_proposals;
update reminder_dot_private.purchase_permissions set active=false where dot_id=fixture.id(3);
set role authenticated;
select fixture.expect_error('No aprobar tras revocación','42501',$$select fixture.decide(public.reminder_dot_purchase_result((fixture.draft(12)->>'id')::uuid))$$);
set role reminder_dot;
select set_config('request.jwt.claim.sub',fixture.id(3)::text,false);
select fixture.expect_error('Revocación de compras','42501',$$select public.reminder_dot_purchase_submit(fixture.id(110),fixture.purchase_request())$$);
select fixture.assert_true(public.reminder_dot_snapshot()->'cases' is not null and public.reminder_dot_spotify_snapshot()='[]',
 'Revocar compras mantiene las lecturas de depósitos y Spotify');
reset role;
update reminder_dot_private.purchase_permissions set active=true where dot_id=fixture.id(3);
