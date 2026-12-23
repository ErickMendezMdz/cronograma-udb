-- Integración incremental de depósitos Dot con Spotify Familiar.
-- Aplicar después de spotify_family.sql y recordatorios_dot.sql.
begin;
alter table reminder_dot_private.proposals add column if not exists spotify_result jsonb not null default '[]'::jsonb;
-- La propuesta conserva el depósito íntegro; la recepción de Recordatorios solo contiene su parte.
do $$ declare c record;
begin
 for c in select conname from pg_constraint where conrelid='reminder_dot_private.proposals'::regclass
  and contype='c' and pg_get_constraintdef(oid) like '%receipt_id%' and pg_get_constraintdef(oid) like '%legacy_payment_id%'
 loop execute format('alter table reminder_dot_private.proposals drop constraint %I',c.conname); end loop;
end $$;
alter table reminder_dot_private.proposals add constraint reminder_dot_proposal_resolution_check check(
 jsonb_typeof(spotify_result)='array' and (
 (status='approved' and (receipt_id is not null or jsonb_array_length(spotify_result)>0) and legacy_payment_id is null)
 or (status='linked' and (receipt_id is not null)<>(legacy_payment_id is not null) and spotify_result='[]'::jsonb)
 or (status in ('pending','rejected') and receipt_id is null and legacy_payment_id is null and spotify_result='[]'::jsonb)));

-- Spotify calcula la deuda con la cuota vigente menos lo efectivamente pagado.
-- Solo mensualidades de miembros activos, hasta el mes corriente de El Salvador.
create or replace function reminder_dot_private.spotify_pending(p_owner uuid)
returns table(member_id uuid,name text,billing_month text,due_cents bigint,paid_cents bigint,pending_cents bigint,payment_id uuid,payment_date date)
language sql stable set search_path=pg_catalog as $$
 select m.id,m.name,to_char(g.month,'YYYY-MM'),(m.monthly_amount*100)::bigint,
  coalesce((p.amount*100)::bigint,0),((m.monthly_amount-coalesce(p.amount,0))*100)::bigint,p.id,p.payment_date
 from public.spotify_family_members m
 cross join lateral generate_series(
   case when m.start_month~'^[0-9]{4}-(0[1-9]|1[0-2])$' and left(m.start_month,4)<>'0000'
     then (m.start_month||'-01')::date end,
   date_trunc('month',now() at time zone 'America/El_Salvador')::date,interval '1 month') g(month)
 left join public.spotify_family_payments p on p.owner_id=m.owner_id and p.member_id=m.id and p.billing_month=to_char(g.month,'YYYY-MM')
 where m.owner_id=p_owner and m.active and m.monthly_amount>coalesce(p.amount,0)
 order by m.display_order,m.id,g.month
$$;
create or replace function public.reminder_dot_spotify_snapshot() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.dot_owner();
begin
 return (select coalesce(jsonb_agg(to_jsonb(t) - 'payment_id' - 'payment_date' order by name,member_id,billing_month),'[]'::jsonb)
 from reminder_dot_private.spotify_pending(v_owner) t);
end $$;
-- Lectura para la revisión exclusiva de Erick, usando la misma representación.
create or replace function public.reminder_dot_spotify_review_snapshot() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer();
begin
 return (select coalesce(jsonb_agg(to_jsonb(t) - 'payment_id' - 'payment_date' order by name,member_id,billing_month),'[]'::jsonb)
 from reminder_dot_private.spotify_pending(v_owner) t);
end $$;

create or replace function reminder_dot_private.spotify_total(p_request jsonb) returns bigint
language sql immutable set search_path=pg_catalog as $$
 select coalesce(sum((x.amount*100)::bigint),0)::bigint
 from jsonb_to_recordset(coalesce(p_request->'spotify_targets','[]'::jsonb)) x(amount numeric)
$$;

create or replace function reminder_dot_private.mixed_normalize(p_owner uuid,p_account uuid,p_payer text,p_amount numeric,p_date date,p_notes text,p_targets jsonb,p_spotify jsonb) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_request jsonb; v_spotify jsonb; v_total bigint;
begin
 v_request:=reminder_dot_private.normalize_receipt(p_owner,p_account,p_payer,p_amount,p_date,p_notes,p_targets);
 if p_spotify is null or jsonb_typeof(p_spotify) is distinct from 'array' or jsonb_array_length(p_spotify)>50 then raise exception 'Destinos Spotify inválidos.' using errcode='22023'; end if;
 if exists(select 1 from jsonb_array_elements(p_spotify) x where jsonb_typeof(x)<>'object' or x-array['member_id','billing_month','amount']<>'{}'::jsonb or jsonb_typeof(x->'amount') is distinct from 'number') then
  raise exception 'Indicá miembro, primera mensualidad e importe de Spotify.' using errcode='22023';
 end if;
 if exists(select 1 from jsonb_to_recordset(p_spotify) x(member_id uuid,billing_month text,amount numeric)
 where member_id is null or billing_month is null or billing_month!~'^[0-9]{4}-(0[1-9]|1[0-2])$' or amount is null or not(amount>0 and amount<=9999999999.99 and amount=trunc(amount,2))) then
  raise exception 'Destino Spotify o importe inválido.' using errcode='22023';
 end if;
 if exists(select 1 from jsonb_to_recordset(p_spotify) x(member_id uuid) group by member_id having count(*)>1) then
  raise exception 'Indicá un único reparto por miembro Spotify, desde su primera cuota pendiente.' using errcode='22023';
 end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by member_id),'[]'::jsonb),coalesce(sum((amount*100)::bigint),0)
 into v_spotify,v_total from jsonb_to_recordset(p_spotify) x(member_id uuid,billing_month text,amount numeric);
 if v_total+coalesce((select sum(x.amount_cents) from jsonb_to_recordset(v_request->'targets') x(amount_cents bigint)),0)>(v_request->>'amount_cents')::bigint then
   raise exception 'La distribución total supera el depósito.' using errcode='22023';
 end if;
 if v_total>0 then v_request:=v_request||jsonb_build_object('spotify_targets',v_spotify); end if;
 return v_request;
end $$;

create or replace function reminder_dot_private.remainder_request(p_request jsonb) returns jsonb
language sql immutable set search_path=pg_catalog as $$
 select (p_request-'spotify_targets')||jsonb_build_object('amount_cents',(p_request->>'amount_cents')::bigint-reminder_dot_private.spotify_total(p_request))
$$;

create or replace function reminder_dot_private.mixed_validate(p_request jsonb) returns void
language plpgsql stable set search_path=pg_catalog as $$
declare v_owner uuid:=(p_request->>'owner_id')::uuid; v_rec jsonb:=reminder_dot_private.remainder_request(p_request);
begin
 if length(p_request->>'payer_name')>200 or length(p_request->>'notes')>1000 then raise exception 'Texto demasiado largo.' using errcode='22023'; end if;
 if not exists(select 1 from public.reminder_savings_accounts where id=(p_request->>'account_id')::uuid and owner_id=v_owner and active) then raise exception 'Cuenta no disponible.' using errcode='42501'; end if;
 if exists(select 1 from jsonb_to_recordset(coalesce(p_request->'spotify_targets','[]'::jsonb)) x(member_id uuid)
 where not exists(select 1 from public.spotify_family_members m where m.id=x.member_id and m.owner_id=v_owner)) then raise exception 'Miembro Spotify ajeno o inexistente.' using errcode='42501'; end if;
 if (v_rec->>'amount_cents')::bigint>0 then
  perform reminder_dot_private.validate_request(v_owner,(v_rec->>'account_id')::uuid,v_rec->>'payer_name',(v_rec->>'amount_cents')::bigint/100.0,
   (v_rec->>'received_at')::date,v_rec->>'notes',reminder_dot_private.targets(v_rec));
 end if;
end $$;

create or replace function reminder_dot_private.spotify_plan(p_request jsonb) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_target record; v_month record; v_first text; v_left bigint; v_piece bigint; v_owner uuid:=(p_request->>'owner_id')::uuid;
 v_apps jsonb:='[]'; v_issues jsonb:='[]';
begin
 for v_target in select * from jsonb_to_recordset(coalesce(p_request->'spotify_targets','[]'::jsonb)) x(member_id uuid,billing_month text,amount numeric)
 loop
  select min(billing_month) into v_first from reminder_dot_private.spotify_pending(v_owner) where member_id=v_target.member_id;
  if v_first is distinct from v_target.billing_month then
   v_issues:=v_issues||jsonb_build_array(jsonb_build_object('reason','spotify_first_pending_changed','member_id',v_target.member_id,'requested_month',v_target.billing_month,'current_first_month',v_first));
   continue;
  end if;
  v_left:=(v_target.amount*100)::bigint;
  for v_month in select * from reminder_dot_private.spotify_pending(v_owner) where member_id=v_target.member_id order by billing_month
  loop
   exit when v_left=0;
   v_piece:=least(v_left,v_month.pending_cents);
   v_apps:=v_apps||jsonb_build_array(jsonb_build_object('member_id',v_month.member_id,'name',v_month.name,'billing_month',v_month.billing_month,
    'due_cents',v_month.due_cents,'paid_before_cents',v_month.paid_cents,'amount_cents',v_piece,
    'paid_after_cents',v_month.paid_cents+v_piece,'pending_after_cents',v_month.pending_cents-v_piece,
    'payment_id',v_month.payment_id,'payment_date',v_month.payment_date));
   v_left:=v_left-v_piece;
  end loop;
  if v_left>0 then v_issues:=v_issues||jsonb_build_array(jsonb_build_object('reason','spotify_amount_exceeds_pending','member_id',v_target.member_id,'excess_cents',v_left)); end if;
 end loop;
 if jsonb_array_length(v_issues)>0 then v_apps:='[]'; end if;
 return jsonb_build_object('applications',v_apps,'issues',v_issues);
end $$;

create or replace function reminder_dot_private.mixed_plan(p_request jsonb) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_rec_request jsonb:=reminder_dot_private.remainder_request(p_request); v_rec jsonb; v_spotify jsonb;
begin
 if not (p_request ? 'spotify_targets') then return public.reminder_receipt_plan(p_request); end if;
 if (v_rec_request->>'amount_cents')::bigint=0 then
  v_rec:=jsonb_build_object('status','ready','request',v_rec_request,'applications','[]'::jsonb,'issues','[]'::jsonb,'applied_cents',0,'recovered_cents',0,'remaining_cents',0);
 else v_rec:=public.reminder_receipt_plan(v_rec_request); end if;
 v_spotify:=reminder_dot_private.spotify_plan(p_request);
 return v_rec||jsonb_build_object('status',case when jsonb_array_length(v_spotify->'issues')>0 or v_rec->>'status'<>'ready' then 'reconciliation_required' else 'ready' end,
  'deposit_cents',(p_request->>'amount_cents')::bigint,'spotify_cents',reminder_dot_private.spotify_total(p_request),
  'spotify_applications',v_spotify->'applications','issues',(v_rec->'issues')||(v_spotify->'issues'),'recordatorios',v_rec);
end $$;

-- Comparar también las porciones ya registradas manualmente, sin atribuir automáticamente coincidencias.
create or replace function reminder_dot_private.mixed_duplicates(p_row reminder_dot_private.proposals) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
declare v_net reminder_dot_private.proposals:=p_row; v_result jsonb;
begin
 v_net.request:=reminder_dot_private.remainder_request(p_row.request);
 select coalesce(jsonb_agg(distinct item order by item),'[]'::jsonb) into v_result from jsonb_array_elements(
  reminder_dot_private.duplicate_candidates(p_row)||
  (case when (v_net.request->>'amount_cents')::bigint>0 then reminder_dot_private.duplicate_candidates(v_net) else '[]'::jsonb end)||
  coalesce((select jsonb_agg(jsonb_build_object('kind','spotify','id',p.id,'payer',m.name||' · '||p.billing_month,'amount',p.amount,'date',p.payment_date,'linked',false))
   from public.spotify_family_payments p join public.spotify_family_members m on m.id=p.member_id and m.owner_id=p.owner_id
   where p.owner_id=p_row.owner_id and p.payment_date=(p_row.request->>'received_at')::date
   and exists(select 1 from jsonb_to_recordset(coalesce(p_row.request->'spotify_targets','[]'::jsonb)) x(member_id uuid) where x.member_id=p.member_id)), '[]'::jsonb)) item;
 return v_result;
end $$;

create or replace function public.reminder_dot_submit_mixed(p_reference text,p_email_message_id text,p_account_id uuid,p_payer_name text,p_amount numeric,p_received_at date,p_notes text,p_targets jsonb,p_spotify_targets jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.dot_owner(); v_ref text:=lower(btrim(p_reference)); v_email text:=nullif(btrim(p_email_message_id),''); v_request jsonb; v_row reminder_dot_private.proposals%rowtype;
begin
 if v_ref is null or length(v_ref) not between 1 and 160 or length(coalesce(v_email,''))>300 then raise exception 'Referencia de depósito inválida.' using errcode='22023'; end if;
 perform public.reminder_lock_owner(v_owner);
 v_request:=reminder_dot_private.mixed_normalize(v_owner,p_account_id,p_payer_name,p_amount,p_received_at,p_notes,p_targets,p_spotify_targets);
 select * into v_row from reminder_dot_private.proposals where owner_id=v_owner and account_id=p_account_id and deposit_reference=v_ref;
 if found then
  if v_row.dot_id<>auth.uid() or v_row.original_request is distinct from v_request then raise exception 'Referencia ya registrada con otros datos.' using errcode='PT409'; end if;
  return jsonb_build_object('proposal_id',v_row.id,'status',v_row.status,'reference',v_ref);
 end if;
 perform reminder_dot_private.mixed_validate(v_request);
 insert into reminder_dot_private.proposals(owner_id,dot_id,account_id,deposit_reference,email_message_id,original_request,request)
 values(v_owner,auth.uid(),p_account_id,v_ref,v_email,v_request,v_request) returning * into v_row;
 return jsonb_build_object('proposal_id',v_row.id,'status',v_row.status,'reference',v_ref);
end $$;

create or replace function public.reminder_dot_review_mixed(p_proposal_id uuid,p_revision integer,p_payer_name text,p_amount numeric,p_received_at date,p_notes text,p_targets jsonb,p_spotify_targets jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype; v_request jsonb;
begin
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 v_request:=reminder_dot_private.mixed_normalize(v_owner,v_row.account_id,p_payer_name,p_amount,p_received_at,p_notes,p_targets,p_spotify_targets);
 perform reminder_dot_private.mixed_validate(v_request);
 if v_request is distinct from v_row.request then
  update reminder_dot_private.proposals set request=v_request,revision=revision+1,updated_at=now() where id=v_row.id returning * into v_row;
 end if;
 return jsonb_build_object('proposal',reminder_dot_private.proposal_view(v_row),'preview',reminder_dot_private.mixed_plan(v_row.request),
 'duplicates',case when v_row.request?'spotify_targets' then reminder_dot_private.mixed_duplicates(v_row) else reminder_dot_private.duplicate_candidates(v_row) end);
end $$;

create or replace function public.reminder_dot_approve_mixed(p_proposal_id uuid,p_revision integer,p_expected_preview jsonb,p_reviewed_duplicates jsonb,p_distinct_deposit boolean default false) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype;
 v_duplicates jsonb; v_plan jsonb; v_rec jsonb; v_receipt uuid; v_payment uuid; v_a record; v_spotify jsonb:='[]';
begin
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.status='approved' then return jsonb_build_object('status','confirmed','receipt_id',v_row.receipt_id,'spotify_result',v_row.spotify_result); end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 if not(v_row.request?'spotify_targets') then
  return public.reminder_dot_approve(p_proposal_id,p_revision,p_expected_preview,p_reviewed_duplicates,p_distinct_deposit);
 end if;
 -- El flujo manual Spotify escribe directamente; estos bloqueos serializan sus modificaciones vigentes.
 lock table public.spotify_family_members,public.spotify_family_payments in share row exclusive mode;
 perform reminder_dot_private.mixed_validate(v_row.request);
 v_duplicates:=reminder_dot_private.mixed_duplicates(v_row);
 if v_duplicates is distinct from p_reviewed_duplicates or (jsonb_array_length(v_duplicates)>0 and p_distinct_deposit is distinct from true) then
  return jsonb_build_object('status','duplicate_review_required','duplicates',v_duplicates);
 end if;
 v_plan:=reminder_dot_private.mixed_plan(v_row.request);
 if v_plan->>'status'<>'ready' or v_plan is distinct from p_expected_preview then
  return jsonb_build_object('status',case when v_plan->>'status'='ready' then 'review_required' else v_plan->>'status' end,'preview',v_plan);
 end if;
 v_rec:=v_plan->'recordatorios';
 if (v_rec->'request'->>'amount_cents')::bigint>0 then
  v_rec:=public.reminder_confirm_receipt(v_owner,v_row.id,v_row.account_id,v_row.request->>'payer_name',
    (v_rec->'request'->>'amount_cents')::bigint/100.0,(v_row.request->>'received_at')::date,
    v_row.request->>'notes',reminder_dot_private.targets(v_row.request),v_rec);
  if v_rec->>'status'<>'confirmed' then
   return jsonb_build_object('status','review_required','preview',reminder_dot_private.mixed_plan(v_row.request));
  end if;
  v_receipt:=(v_rec->>'receipt_id')::uuid;
 end if;
 for v_a in select * from jsonb_to_recordset(v_plan->'spotify_applications')
  x(member_id uuid,name text,billing_month text,paid_before_cents bigint,amount_cents bigint,paid_after_cents bigint,payment_id uuid)
 loop
  -- Se agrega exactamente el saldo aplicado, sin sobreescribir una cuota pagada.
  insert into public.spotify_family_payments(owner_id,member_id,billing_month,amount,payment_date,payment_method,notes)
   values(v_owner,v_a.member_id,v_a.billing_month,v_a.paid_after_cents/100.0,(v_row.request->>'received_at')::date,'Cuenta Banco',
     concat_ws(E'\n',nullif(v_row.request->>'notes',''),'Depósito Dot: '||v_row.deposit_reference))
   on conflict(member_id,billing_month) do update set amount=excluded.amount,payment_date=excluded.payment_date,
     payment_method=excluded.payment_method,notes=concat_ws(E'\n',nullif(public.spotify_family_payments.notes,''),excluded.notes)
   where public.spotify_family_payments.owner_id=v_owner and public.spotify_family_payments.id=v_a.payment_id
     and public.spotify_family_payments.amount=v_a.paid_before_cents/100.0 returning id into v_payment;
  if not found then raise exception 'La mensualidad cambió; revisá nuevamente.' using errcode='PT409'; end if;
  v_spotify:=v_spotify||jsonb_build_array(jsonb_build_object('payment_id',v_payment,'member_id',v_a.member_id,'name',v_a.name,'billing_month',v_a.billing_month,
    'paid_before_cents',v_a.paid_before_cents,'amount_cents',v_a.amount_cents,'paid_after_cents',v_a.paid_after_cents));
 end loop;
 update reminder_dot_private.proposals set status='approved',receipt_id=v_receipt,spotify_result=v_spotify,updated_at=now(),
  resolution_note=case when jsonb_array_length(v_duplicates)>0 then 'Propietario confirmó depósito distinto tras revisar coincidencias' else null end where id=v_row.id;
 return jsonb_build_object('status','confirmed','receipt_id',v_receipt,'spotify_result',v_spotify);
end $$;

create or replace function reminder_dot_private.proposal_view(p_row reminder_dot_private.proposals) returns jsonb
language sql stable set search_path=pg_catalog as $$
 select jsonb_build_object('id',p_row.id,'reference',p_row.deposit_reference,'email_message_id',p_row.email_message_id,
 'status',p_row.status,'revision',p_row.revision,'created_at',p_row.created_at,'updated_at',p_row.updated_at,
 'spotify_result',p_row.spotify_result,'receipt_id',p_row.receipt_id,'legacy_payment_id',p_row.legacy_payment_id,'resolution_note',p_row.resolution_note,
 'request',jsonb_build_object('p_account_id',p_row.request->>'account_id','p_payer_name',p_row.request->>'payer_name','p_amount',(p_row.request->>'amount_cents')::bigint/100.0,'p_received_at',p_row.request->>'received_at','p_notes',p_row.request->>'notes','p_targets',reminder_dot_private.targets(p_row.request))||(case when p_row.request?'spotify_targets' then jsonb_build_object('p_spotify_targets',p_row.request->'spotify_targets') else '{}'::jsonb end))
$$;

create or replace function public.reminder_dot_review(p_proposal_id uuid,p_revision integer,p_payer_name text,p_amount numeric,p_received_at date,p_notes text,p_targets jsonb) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype; v_request jsonb;
begin
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.request?'spotify_targets' then raise exception 'Esta propuesta incluye Spotify. Actualizá el portal para revisarla.' using errcode='PT409'; end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 v_request:=reminder_dot_private.validate_request(v_owner,v_row.account_id,p_payer_name,p_amount,p_received_at,p_notes,p_targets);
 if v_request is distinct from v_row.request then
  update reminder_dot_private.proposals set request=v_request,revision=revision+1,updated_at=now() where id=v_row.id returning * into v_row;
 end if;
 return jsonb_build_object('proposal',reminder_dot_private.proposal_view(v_row),'preview',public.reminder_receipt_plan(v_row.request),'duplicates',reminder_dot_private.duplicate_candidates(v_row));
end $$;

create or replace function public.reminder_dot_approve(p_proposal_id uuid,p_revision integer,p_expected_preview jsonb,p_reviewed_duplicates jsonb,p_distinct_deposit boolean default false) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype; v_duplicates jsonb; v_result jsonb;
begin
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.request?'spotify_targets' then raise exception 'Esta propuesta incluye Spotify. Actualizá el portal para revisarla.' using errcode='PT409'; end if;
 if v_row.status='approved' then return jsonb_build_object('status','confirmed','receipt_id',v_row.receipt_id); end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 -- Todas las escrituras actuales usan el mismo bloqueo por propietario. Revisión de duplicados bajo ese bloqueo.
 v_duplicates:=reminder_dot_private.duplicate_candidates(v_row);
 if v_duplicates is distinct from p_reviewed_duplicates or (jsonb_array_length(v_duplicates)>0 and p_distinct_deposit is distinct from true) then
  return jsonb_build_object('status','duplicate_review_required','duplicates',v_duplicates);
 end if;
 perform reminder_dot_private.validate_request(v_owner,v_row.account_id,v_row.request->>'payer_name',(v_row.request->>'amount_cents')::bigint/100.0,(v_row.request->>'received_at')::date,v_row.request->>'notes',reminder_dot_private.targets(v_row.request));
 v_result:=public.reminder_confirm_receipt(v_owner,v_row.id,v_row.account_id,v_row.request->>'payer_name',(v_row.request->>'amount_cents')::bigint/100.0,
  (v_row.request->>'received_at')::date,v_row.request->>'notes',reminder_dot_private.targets(v_row.request),p_expected_preview);
 if v_result->>'status'='confirmed' then
  update reminder_dot_private.proposals set status='approved',receipt_id=(v_result->>'receipt_id')::uuid,updated_at=now(),
   resolution_note=case when jsonb_array_length(v_duplicates)>0 then 'Propietario confirmó depósito distinto tras revisar coincidencias' else null end where id=v_row.id;
 end if;
 return v_result;
end $$;

create or replace function public.reminder_dot_link(p_proposal_id uuid,p_revision integer,p_kind text,p_movement_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid:=reminder_dot_private.reviewer(); v_row reminder_dot_private.proposals%rowtype; v_candidates jsonb;
begin
 perform public.reminder_lock_owner(v_owner);
 select * into v_row from reminder_dot_private.proposals where id=p_proposal_id and owner_id=v_owner for update;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 if v_row.request?'spotify_targets' then raise exception 'Esta propuesta incluye Spotify. Actualizá el portal para revisarla.' using errcode='PT409'; end if;
 if v_row.status='linked' and (v_row.receipt_id=p_movement_id or v_row.legacy_payment_id=p_movement_id) then return reminder_dot_private.proposal_view(v_row); end if;
 if v_row.status<>'pending' or v_row.revision is distinct from p_revision then raise exception 'La propuesta cambió; recargá la lista.' using errcode='PT409'; end if;
 v_candidates:=reminder_dot_private.duplicate_candidates(v_row);
 if not exists(select 1 from jsonb_to_recordset(v_candidates) x(kind text,id uuid,linked boolean) where x.kind=p_kind and x.id=p_movement_id and not x.linked) then
  raise exception 'Movimiento inexistente, ajeno, distinto o ya vinculado.' using errcode='42501'; end if;
 update reminder_dot_private.proposals set status='linked',receipt_id=case when p_kind='receipt' then p_movement_id end,
 legacy_payment_id=case when p_kind='legacy' then p_movement_id end,resolution_note='Propietario vinculó el depósito a un movimiento existente',updated_at=now()
 where id=v_row.id returning * into v_row;
 return reminder_dot_private.proposal_view(v_row);
end $$;

revoke all on function reminder_dot_private.spotify_pending(uuid),reminder_dot_private.spotify_total(jsonb),reminder_dot_private.mixed_normalize(uuid,uuid,text,numeric,date,text,jsonb,jsonb),reminder_dot_private.remainder_request(jsonb),reminder_dot_private.mixed_validate(jsonb),reminder_dot_private.spotify_plan(jsonb),reminder_dot_private.mixed_plan(jsonb),reminder_dot_private.mixed_duplicates(reminder_dot_private.proposals)
 from public,anon,authenticated,reminder_dot;
revoke all on function public.reminder_dot_spotify_snapshot(),public.reminder_dot_spotify_review_snapshot(),
 public.reminder_dot_submit_mixed(text,text,uuid,text,numeric,date,text,jsonb,jsonb),public.reminder_dot_review_mixed(uuid,integer,text,numeric,date,text,jsonb,jsonb),public.reminder_dot_approve_mixed(uuid,integer,jsonb,jsonb,boolean)
 from public,anon,authenticated,reminder_dot;
grant execute on function public.reminder_dot_spotify_snapshot(),public.reminder_dot_submit_mixed(text,text,uuid,text,numeric,date,text,jsonb,jsonb) to reminder_dot;
grant execute on function public.reminder_dot_spotify_review_snapshot(),public.reminder_dot_review_mixed(uuid,integer,text,numeric,date,text,jsonb,jsonb),public.reminder_dot_approve_mixed(uuid,integer,jsonb,jsonb,boolean) to authenticated;
do $$ begin
 if exists(select 1 from pg_class where oid in('public.spotify_family_members'::regclass,'public.spotify_family_payments'::regclass)
    and (has_table_privilege('reminder_dot',oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
    or has_any_column_privilege('reminder_dot',oid,'SELECT,INSERT,UPDATE,REFERENCES'))) then
   raise exception 'Dot tiene acceso directo inesperado a Spotify.';
 end if;
end $$;
commit;
