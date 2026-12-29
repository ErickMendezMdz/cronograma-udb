-- Incremental sobre recordatorios_transicion.sql. Ejecutar una vez junto al frontend actualizado.
begin;

-- NULL conserva las dos fechas heredadas. Una lista vacía es una elección explícita.
alter table public.reminder_shared_purchases
  add column if not exists opportunities date[],
  add column if not exists estimated_cut_date date,
  add column if not exists estimated_due_date date,
  add column if not exists calendar_version integer not null default 0,
  alter column first_opportunity drop not null,
  alter column second_opportunity drop not null,
  alter column first_installment_date drop not null,
  drop constraint if exists reminder_purchase_calendar_check,
  add constraint reminder_purchase_calendar_check check (
    (opportunities is null and first_opportunity is not null and second_opportunity is not null
      and first_installment_date is not null)
    or (opportunities is not null and installment_count=1 and array_position(opportunities,null) is null
      and (first_opportunity is null)=(second_opportunity is null))
  ),
  drop constraint if exists reminder_purchase_bank_dates_check,
  add constraint reminder_purchase_bank_dates_check check (
    (estimated_cut_date is null and estimated_due_date is null)
    or (estimated_cut_date is not null and estimated_due_date is not null
      and estimated_cut_date>=purchase_date and estimated_due_date>estimated_cut_date)
  );

create table if not exists public.reminder_opportunity_changes (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  case_id uuid not null,
  purchase_id uuid not null,
  changed_at timestamptz not null default clock_timestamp(),
  previous_dates date[] not null,
  new_dates date[] not null,
  calendar_version integer not null,
  unique (owner_id,purchase_id,calendar_version)
);
alter table public.reminder_opportunity_changes enable row level security;
revoke all on public.reminder_opportunity_changes from public,anon,authenticated;
grant select on public.reminder_opportunity_changes to authenticated;
drop policy if exists reminder_opportunity_changes_read on public.reminder_opportunity_changes;
create policy reminder_opportunity_changes_read on public.reminder_opportunity_changes
  for select to authenticated using (owner_id=(select auth.uid()));

-- Una misma función para la vista previa y el guardado. Las fechas son civiles.
create or replace function public.reminder_purchase_calendar(
  p_owner uuid, p_date date, p_card uuid, p_cut date, p_due date
) returns jsonb language plpgsql stable set search_path=pg_catalog as $$
declare
  v_card public.reminder_credit_cards%rowtype;
  v_month date;
  v_end date;
  v_dates date[]:=array[]::date[];
  v_day date;
begin
  if p_date is null or not isfinite(p_date) then
    raise exception 'Indicá una fecha de compra válida.' using errcode='22023';
  end if;
  v_month:=date_trunc('month',p_date)::date;
  if p_card is not null then
    select * into v_card from public.reminder_credit_cards where id=p_card and owner_id=p_owner;
    if not found then raise exception 'Tarjeta inexistente o ajena.' using errcode='42501'; end if;
    if p_cut is null and p_due is null then
      if extract(day from p_date)>v_card.cut_day then v_month:=(v_month+interval '1 month')::date; end if;
      p_cut:=least(v_month+v_card.cut_day-1,(v_month+interval '1 month')::date-1);
      p_due:=least(v_month+v_card.due_day-1,(v_month+interval '1 month')::date-1);
      if p_due<=p_cut then
        v_month:=(v_month+interval '1 month')::date;
        p_due:=least(v_month+v_card.due_day-1,(v_month+interval '1 month')::date-1);
      end if;
    end if;
    if p_cut is null or p_due is null or not isfinite(p_cut) or not isfinite(p_due)
      or p_cut<p_date or p_due<=p_cut then
      raise exception 'El corte debe ser igual o posterior a la compra y el pago posterior al corte.' using errcode='22023';
    end if;
  elsif p_cut is not null or p_due is not null then
    raise exception 'Las fechas bancarias requieren tarjeta.' using errcode='22023';
  end if;

  v_month:=date_trunc('month',p_date)::date;
  while (p_due is null and cardinality(v_dates)<2) or v_month<=p_due loop
    v_end:=(v_month+interval '1 month')::date;
    foreach v_day in array array[v_month+14,least(v_month+29,v_end-1)] loop
      if v_day>p_date and (p_due is null or v_day<=p_due) then
        v_dates:=array_append(v_dates,v_day);
        exit when p_due is null and cardinality(v_dates)=2;
      end if;
    end loop;
    v_month:=v_end;
  end loop;
  if cardinality(v_dates)=0 then v_dates:=array[p_due]; end if;
  return jsonb_build_object('dates',v_dates,'cutDate',p_cut,'dueDate',p_due);
end $$;
revoke all on function public.reminder_purchase_calendar(uuid,date,uuid,date,date) from public,anon,authenticated;

create or replace function public.reminder_preview_opportunities(
  p_purchase_date date,p_card_id uuid,p_cut_date date default null,p_due_date date default null,
  p_purchase_id uuid default null
) returns jsonb language plpgsql stable security definer set search_path=pg_catalog as $$
declare
  v_owner uuid:=auth.uid();
  v_protected boolean:=false;
  v_case uuid;
begin
  if v_owner is null then raise exception 'Sesión requerida.' using errcode='42501'; end if;
  if p_purchase_id is not null then
    select case_id into v_case from public.reminder_shared_purchases where owner_id=v_owner and id=p_purchase_id;
    if not found then raise exception 'Compra inexistente o ajena.' using errcode='42501'; end if;
    v_protected:=public.reminder_case_has_history(v_owner,v_case);
  end if;
  return public.reminder_purchase_calendar(v_owner,p_purchase_date,p_card_id,p_cut_date,p_due_date)
    || jsonb_build_object('protected',v_protected);
end $$;
revoke all on function public.reminder_preview_opportunities(date,uuid,date,date,uuid) from public,anon,authenticated;
grant execute on function public.reminder_preview_opportunities(date,uuid,date,date,uuid) to authenticated;

create or replace function public.reminder_save_purchase(p_owner uuid,p_case uuid,p_purchase uuid,p_data jsonb)
returns uuid language plpgsql set search_path=pg_catalog as $$
declare v_case_type text; v_amount numeric:=(p_data->>'amount')::numeric; v_card uuid:=nullif(p_data->>'cardId','')::uuid;
 v_count integer:=coalesce((p_data->>'installmentCount')::integer,1); v_person record; v_share numeric;
 v_total numeric:=0; v_people integer; v_id uuid:=p_purchase; v_existing public.reminder_shared_purchases%rowtype;
 v_date date:=(p_data->>'purchaseDate')::date;
 v_calendar jsonb:=p_data->'calendar';
 v_preview jsonb;
 v_dates date[];
 v_previous date[];
 v_cut date;
 v_due date;
 v_protected boolean:=false;
 v_changed boolean:=false;
begin
 select case_type into v_case_type from public.reminder_shared_cases where owner_id=p_owner and id=p_case for update;
 if not found then raise exception 'Caso inexistente o ajeno.' using errcode='42501'; end if;
 if v_amount is null or not(v_amount>0 and v_amount<=9999999999.99 and v_amount=trunc(v_amount,2)) or v_count<1 then raise exception 'Importe o cuotas inválidos.' using errcode='22023'; end if;
 if v_card is not null and not exists(select 1 from public.reminder_credit_cards where owner_id=p_owner and id=v_card) then raise exception 'Tarjeta ajena.' using errcode='42501'; end if;
 select count(*) into v_people from public.reminder_case_participants where owner_id=p_owner and case_id=p_case;
 if v_people=0 then raise exception 'El caso necesita responsables.' using errcode='22023'; end if;
 if p_purchase is not null then
   select * into v_existing from public.reminder_shared_purchases where owner_id=p_owner and case_id=p_case and id=p_purchase for update;
   if not found then raise exception 'Compra inexistente o ajena.' using errcode='42501'; end if;
   v_protected:=public.reminder_case_has_history(p_owner,p_case);
   if v_protected and (v_existing.amount<>v_amount or v_existing.card_id is distinct from v_card
     or v_existing.installment_count<>v_count or v_existing.purchase_date is distinct from v_date
     or (v_case_type='installment' and exists(
       select 1 from public.reminder_purchase_shares s where s.owner_id=p_owner and s.purchase_id=p_purchase
       and s.amount is distinct from coalesce((p_data->'participantAmounts'->>s.participant_id::text)::numeric,0)
     ))) then
     raise exception 'El calendario o reparto tiene historial financiero; requiere conciliación.' using errcode='23503';
   end if;
 end if;

 if v_case_type='shared' then
   if v_count<>1 or p_data ?| array['firstOpportunity','secondOpportunity','firstInstallmentDate']
     or (p_purchase is not null and (p_data->>'calendarVersion')::integer is distinct from v_existing.calendar_version) then
     raise exception 'La compra o sus oportunidades cambiaron. Recargá la página antes de guardar.' using errcode='PT409';
   end if;
   if v_date is null or not isfinite(v_date) or nullif(btrim(p_data->>'description'),'') is null then
     raise exception 'Completá la fecha y la descripción de la compra.' using errcode='22023';
   end if;
   v_previous:=coalesce(v_existing.opportunities,array[v_existing.first_opportunity,v_existing.second_opportunity]);
   if v_calendar is null or v_calendar='null'::jsonb then
     -- Editar solo la descripción o el importe conserva incluso las fechas heredadas atípicas.
     if p_purchase is null or v_date<>v_existing.purchase_date or v_card is distinct from v_existing.card_id then
       raise exception 'Revisá las oportunidades antes de guardar. Recargá la página si usás una versión anterior.' using errcode='PT409';
     end if;
     v_dates:=v_existing.opportunities;
     v_cut:=v_existing.estimated_cut_date;
     v_due:=v_existing.estimated_due_date;
   else
     if jsonb_typeof(v_calendar->'dates') is distinct from 'array' then
       raise exception 'Se requiere una lista de oportunidades.' using errcode='22023';
     end if;
     v_cut:=(v_calendar->>'cutDate')::date;
     v_due:=(v_calendar->>'dueDate')::date;
     if v_protected and ((v_calendar->>'manualBankDates')::boolean is true or
       (v_existing.estimated_cut_date is not null and
       (v_cut is distinct from v_existing.estimated_cut_date or v_due is distinct from v_existing.estimated_due_date))) then
       raise exception 'Solo se pueden ajustar las oportunidades del historial protegido.' using errcode='23503';
     end if;
     if v_card is not null and (v_cut is null or v_due is null) then
       raise exception 'Faltan las fechas bancarias.' using errcode='22023';
     end if;
     -- Las correcciones explícitas y el ciclo guardado se validan sin sustituirlos por el catálogo actual.
     if (v_calendar->>'manualBankDates')::boolean is true or
        (v_existing.estimated_cut_date=v_cut and v_existing.estimated_due_date=v_due
         and v_existing.purchase_date=v_date and v_existing.card_id=v_card) then
       v_preview:=public.reminder_purchase_calendar(p_owner,v_date,v_card,v_cut,v_due);
     else
       v_preview:=public.reminder_purchase_calendar(p_owner,v_date,v_card,null,null);
     end if;
     if v_preview->'cutDate' is distinct from v_calendar->'cutDate'
       or v_preview->'dueDate' is distinct from v_calendar->'dueDate'
       or ((v_calendar->>'manualDates')::boolean is not true and v_preview->'dates'<>v_calendar->'dates') then
       raise exception 'El calendario cambió. Revisá las fechas antes de guardar.' using errcode='PT409';
     end if;
     select array(select value::date from jsonb_array_elements_text(v_calendar->'dates')) into v_dates;
     if (v_card is not null and cardinality(v_dates)=0) or exists(
       select 1 from unnest(v_dates) with ordinality d(day,pos)
       where day is null or not isfinite(day) or day<=v_date or day>v_due or day<=v_dates[pos-1]
     ) then
       raise exception 'Usá fechas únicas y ordenadas, posteriores a la compra y hasta el pago al banco.' using errcode='22023';
     end if;
     v_changed:=p_purchase is not null and (v_dates is distinct from v_previous
       or (not v_protected and (v_cut is distinct from v_existing.estimated_cut_date or v_due is distinct from v_existing.estimated_due_date
       or v_date<>v_existing.purchase_date or v_card is distinct from v_existing.card_id)));
     if v_protected and not v_changed then v_dates:=v_existing.opportunities; end if;
   end if;
   if v_id is null then
     insert into public.reminder_shared_purchases(owner_id,case_id,card_id,description,purchase_date,amount,
       opportunities,estimated_cut_date,estimated_due_date)
     values(p_owner,p_case,v_card,btrim(p_data->>'description'),v_date,v_amount,v_dates,v_cut,v_due) returning id into v_id;
   else
     if v_protected and v_changed and v_existing.description is distinct from btrim(p_data->>'description') then
       raise exception 'Guardá las oportunidades por separado de la descripción.' using errcode='23503';
     end if;
     if v_changed then
       insert into public.reminder_opportunity_changes(owner_id,case_id,purchase_id,previous_dates,new_dates,calendar_version)
       values(p_owner,p_case,v_id,v_previous,v_dates,v_existing.calendar_version+1);
     end if;
     if v_protected then
       -- Una edición protegida jamás reescribe responsabilidades ni datos financieros.
       update public.reminder_shared_purchases set description=btrim(p_data->>'description'),
         opportunities=v_dates,calendar_version=calendar_version+v_changed::integer where id=v_id;
       return v_id;
     end if;
     update public.reminder_shared_purchases set card_id=v_card,description=btrim(p_data->>'description'),
       purchase_date=v_date,amount=v_amount,opportunities=v_dates,estimated_cut_date=v_cut,estimated_due_date=v_due,
       calendar_version=calendar_version+v_changed::integer where id=v_id;
     -- Un ajuste de fechas o descripción tampoco redistribuye aportes del flujo heredado.
     if v_existing.amount=v_amount then return v_id; end if;
   end if;
 elsif v_protected then
   if v_existing.first_opportunity is distinct from (p_data->>'firstOpportunity')::date
     or v_existing.second_opportunity is distinct from (p_data->>'secondOpportunity')::date
     or v_existing.first_installment_date is distinct from coalesce((p_data->>'firstInstallmentDate')::date,(p_data->>'firstOpportunity')::date) then
     raise exception 'El calendario o reparto tiene historial financiero; requiere conciliación.' using errcode='23503';
   end if;
   update public.reminder_shared_purchases set description=btrim(p_data->>'description') where id=p_purchase;
   return p_purchase;
 elsif v_id is null then
   insert into public.reminder_shared_purchases(owner_id,case_id,card_id,description,purchase_date,amount,first_opportunity,second_opportunity,installment_count,first_installment_date)
   values(p_owner,p_case,v_card,btrim(p_data->>'description'),v_date,v_amount,(p_data->>'firstOpportunity')::date,(p_data->>'secondOpportunity')::date,v_count,coalesce((p_data->>'firstInstallmentDate')::date,(p_data->>'firstOpportunity')::date)) returning id into v_id;
 else
   update public.reminder_shared_purchases set card_id=v_card,description=btrim(p_data->>'description'),purchase_date=v_date,amount=v_amount,first_opportunity=(p_data->>'firstOpportunity')::date,second_opportunity=(p_data->>'secondOpportunity')::date,installment_count=v_count,first_installment_date=coalesce((p_data->>'firstInstallmentDate')::date,(p_data->>'firstOpportunity')::date) where id=v_id;
 end if;
 for v_person in select id from public.reminder_case_participants where owner_id=p_owner and case_id=p_case loop
   v_share:=case when v_case_type='shared' then ceil(v_amount*100/v_people)/100 else coalesce((p_data->'participantAmounts'->>v_person.id::text)::numeric,0) end;
   if not(v_share>=0 and v_share<=9999999999.99 and v_share=trunc(v_share,2)) then raise exception 'Responsabilidad inválida.' using errcode='22023'; end if;
   v_total:=v_total+v_share;
   insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount) values(p_owner,v_id,v_person.id,v_share)
     on conflict(purchase_id,participant_id) do update set amount=excluded.amount;
 end loop;
 if v_case_type='installment' and v_total<>v_amount then raise exception 'Las responsabilidades deben sumar el monto.' using errcode='22023'; end if;
 return v_id;
end $$;
revoke all on function public.reminder_save_purchase(uuid,uuid,uuid,jsonb) from public,anon,authenticated;

create or replace function public.reminder_manage_setup(p_owner_id uuid,p_action text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare v_id uuid:=nullif(p_data->>'id','')::uuid; v_case uuid:=nullif(p_data->>'caseId','')::uuid;
 v_person uuid; v_name text; v_idx integer:=0; v_amounts jsonb:='{}'; v_purchase jsonb; v_type text;
begin
 if auth.uid() is null or p_owner_id is distinct from auth.uid() then raise exception 'Sesión ajena.' using errcode='42501'; end if;
 perform public.reminder_lock_owner(p_owner_id);
 case p_action
 when 'create_card' then
   insert into public.reminder_credit_cards(owner_id,name,bank,cut_day,due_day) values(p_owner_id,btrim(p_data->>'name'),btrim(p_data->>'bank'),(p_data->>'cutDay')::integer,(p_data->>'dueDay')::integer) returning id into v_id;
 when 'update_card' then
   update public.reminder_credit_cards set name=btrim(p_data->>'name'),bank=btrim(p_data->>'bank'),cut_day=(p_data->>'cutDay')::integer,due_day=(p_data->>'dueDay')::integer where owner_id=p_owner_id and id=v_id;
 when 'delete_card' then
   if exists(select 1 from public.reminder_shared_purchases where owner_id=p_owner_id and card_id=v_id and public.reminder_case_has_history(p_owner_id,case_id))
    or exists(select 1 from public.reminder_fund_allocations where owner_id=p_owner_id and card_id=v_id and public.reminder_case_has_history(p_owner_id,case_id))
    or exists(select 1 from public.reminder_shared_payments where owner_id=p_owner_id and card_id=v_id and public.reminder_case_has_history(p_owner_id,case_id)) then raise exception 'Tarjeta con historial protegido; requiere conciliación.' using errcode='23503'; end if;
   delete from public.reminder_credit_cards where owner_id=p_owner_id and id=v_id;
 when 'create_account' then
   insert into public.reminder_savings_accounts(owner_id,name,bank,account_type) values(p_owner_id,btrim(p_data->>'name'),btrim(p_data->>'bank'),p_data->>'accountType') returning id into v_id;
 when 'update_account' then
   update public.reminder_savings_accounts set name=btrim(p_data->>'name'),bank=btrim(p_data->>'bank'),account_type=p_data->>'accountType' where owner_id=p_owner_id and id=v_id;
 when 'delete_account' then
   if exists(select 1 from public.reminder_shared_payments where owner_id=p_owner_id and account_id=v_id and public.reminder_case_has_history(p_owner_id,case_id))
    or exists(select 1 from public.reminder_fund_allocations where owner_id=p_owner_id and account_id=v_id and public.reminder_case_has_history(p_owner_id,case_id)) then raise exception 'Cuenta con historial protegido; requiere conciliación.' using errcode='23503'; end if;
   delete from public.reminder_savings_accounts where owner_id=p_owner_id and id=v_id;
 when 'create_case' then
   v_type:=coalesce(p_data->>'caseType','shared');
   if coalesce(jsonb_array_length(p_data->'participantNames'),0)<1 then
     raise exception 'El caso necesita al menos un responsable.' using errcode='22023';
   end if;
   if exists(select 1 from jsonb_array_elements_text(p_data->'participantNames') n
     group by lower(btrim(n)) having count(*)>1 or nullif(lower(btrim(n)),'') is null) then
     raise exception 'Usá nombres distintos y no vacíos.' using errcode='22023';
   end if;
   insert into public.reminder_shared_cases(owner_id,case_type,title,notes) values(p_owner_id,v_type,btrim(p_data->>'title'),btrim(p_data->>'notes')) returning id into v_id;
   for v_name in select jsonb_array_elements_text(p_data->'participantNames') loop
     insert into public.reminder_case_participants(owner_id,case_id,name,is_owner,display_order) values(p_owner_id,v_id,btrim(v_name),lower(btrim(v_name))='yo',case when lower(btrim(v_name))='yo' then 999 else v_idx end) returning id into v_person;
     v_amounts:=v_amounts||jsonb_build_object(v_person,coalesce(p_data->'participantAmounts'->v_idx,'0'::jsonb));
     v_idx:=v_idx+1;
   end loop;
   v_purchase:=p_data->'purchase'||jsonb_build_object('participantAmounts',v_amounts);
   perform public.reminder_save_purchase(p_owner_id,v_id,null,v_purchase);
 when 'add_purchase' then v_id:=public.reminder_save_purchase(p_owner_id,v_case,null,p_data->'purchase');
 when 'update_purchase' then v_id:=public.reminder_save_purchase(p_owner_id,v_case,v_id,p_data->'purchase');
 when 'delete_purchase' then
   select case_id into v_case from public.reminder_shared_purchases where owner_id=p_owner_id and id=v_id;
   if public.reminder_case_has_history(p_owner_id,v_case) then raise exception 'Compra con historial protegido; requiere conciliación.' using errcode='23503'; end if;
   delete from public.reminder_shared_purchases where owner_id=p_owner_id and id=v_id;
 when 'update_case' then update public.reminder_shared_cases set title=btrim(p_data->>'title'),notes=btrim(p_data->>'notes') where owner_id=p_owner_id and id=v_id;
 when 'close_case' then update public.reminder_shared_cases set status=case when (p_data->>'closed')::boolean then 'closed' else 'active' end where owner_id=p_owner_id and id=v_id;
 when 'delete_case' then
   if public.reminder_case_has_history(p_owner_id,v_id) then raise exception 'Caso con historial protegido; requiere conciliación.' using errcode='23503'; end if;
   delete from public.reminder_shared_cases where owner_id=p_owner_id and id=v_id;
 when 'update_participant' then update public.reminder_case_participants set name=btrim(p_data->>'name') where owner_id=p_owner_id and id=v_id;
 when 'delete_participant' then
   select case_id into v_case from public.reminder_case_participants where owner_id=p_owner_id and id=v_id;
   if (select count(*) from public.reminder_case_participants where owner_id=p_owner_id and case_id=v_case)<=1 then
     raise exception 'El caso debe conservar al menos un responsable.' using errcode='22023';
   end if;
   if public.reminder_case_has_history(p_owner_id,v_case) then raise exception 'Responsable con historial protegido; requiere conciliación.' using errcode='23503'; end if;
   delete from public.reminder_case_participants where owner_id=p_owner_id and id=v_id and not is_owner;
   if not found then raise exception 'Responsable inexistente o protegido.' using errcode='42501'; end if;
   if exists(select 1 from public.reminder_shared_cases where owner_id=p_owner_id and id=v_case and case_type='shared') then
     update public.reminder_purchase_shares s set amount=ceil(p.amount*100/(select count(*) from public.reminder_case_participants where owner_id=p_owner_id and case_id=v_case))/100
       from public.reminder_shared_purchases p where p.owner_id=p_owner_id and p.case_id=v_case and s.owner_id=p_owner_id and s.purchase_id=p.id;
   end if;
   return jsonb_build_object('status','confirmed','id',v_id);
 else raise exception 'Operación inválida.' using errcode='22023';
 end case;
 if not found and p_action not in ('add_purchase','update_purchase','create_case') then raise exception 'Registro inexistente o ajeno.' using errcode='42501'; end if;
 return jsonb_build_object('status','confirmed','id',v_id);
end $$;
revoke all on function public.reminder_manage_setup(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.reminder_manage_setup(uuid,text,jsonb) to authenticated;

notify pgrst,'reload schema';
commit;
