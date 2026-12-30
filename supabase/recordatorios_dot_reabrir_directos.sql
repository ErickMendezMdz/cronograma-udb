-- Incremental sobre recordatorios_redondeo.sql. Solo propuestas directas a TC.
begin;

-- El rechazo anterior se conserva antes de liberar los campos de decisión.
alter table reminder_dot_private.direct_proposals
  add column if not exists reopen_history jsonb not null default '[]'::jsonb;

create or replace function reminder_dot_private.direct_view(p reminder_dot_private.direct_proposals)
returns jsonb language sql stable set search_path=pg_catalog as $$
  select jsonb_build_object('id',p.id,'revision',p.revision,'status',p.status,'reference',p.reference,
    'amount',p.amount,'paid_at',p.paid_at,'payment_id',p.payment_id,'preview',p.preview,
    'reopen_history',coalesce((select jsonb_agg(x-'preview'-'decided_by'-'reopened_by' order by pos)
      from jsonb_array_elements(p.reopen_history) with ordinality h(x,pos)),'[]'::jsonb))
$$;

create or replace function public.reminder_dot_reopen_direct(
  p_proposal_id uuid,p_revision integer,p_expected_preview jsonb
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
  v_owner uuid:=reminder_dot_private.reviewer();
  v_row reminder_dot_private.direct_proposals%rowtype;
  v_history jsonb;
  v_plan jsonb;
begin
  perform public.reminder_lock_owner(v_owner);
  select * into v_row from reminder_dot_private.direct_proposals
    where owner_id=v_owner and id=p_proposal_id for update;
  if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
  if v_row.status<>'rejected' then
    raise exception 'Solo se pueden reabrir propuestas rechazadas.' using errcode='PT409';
  end if;
  if v_row.revision is distinct from p_revision or v_row.preview is distinct from p_expected_preview then
    raise exception 'La revisión cambió. Volvé a consultar la propuesta.' using errcode='PT409';
  end if;
  perform 1 from reminder_dot_private.identities
    where owner_id=v_owner and dot_id=v_row.dot_id and active for share;
  if not found then raise exception 'Acceso de Dot revocado.' using errcode='42501'; end if;

  -- La aprobación usa el ID de propuesta como clave de operación.
  if v_row.payment_id is not null or exists (
    select 1 from public.reminder_financial_operations where owner_id=v_owner and id=v_row.id
  ) or exists (
    select 1 from public.reminder_shared_payments where owner_id=v_owner and operation_id=v_row.id
  ) then
    raise exception 'La propuesta ya tiene una operación financiera.' using errcode='PT409';
  end if;

  v_history:=v_row.reopen_history||jsonb_build_array(jsonb_build_object(
    'revision',v_row.revision,'status',v_row.status,'preview',v_row.preview,
    'decided_at',v_row.decided_at,'decided_by',v_row.decided_by,
    'reopened_at',clock_timestamp(),'reopened_by',v_owner));
  -- Un redondeo rechazado solo puede volver a marcarse expresamente.
  v_row.preview:=v_row.preview-'rounding';
  v_plan:=reminder_dot_private.direct_plan(v_row);
  if exists(select 1 from jsonb_array_elements(v_plan->'duplicates') d where (d->>'same_reference')::boolean) then
    raise exception 'Ya existe un pago con esa referencia.' using errcode='PT409';
  end if;
  if v_plan->>'issue' is not null then
    raise exception '%',v_plan->>'issue' using errcode='PT409';
  end if;
  update reminder_dot_private.direct_proposals
    set status='pending',revision=revision+1,preview=v_plan,reopen_history=v_history,
        decided_at=null,decided_by=null
    where id=v_row.id and owner_id=v_owner returning * into v_row;
  return reminder_dot_private.direct_view(v_row);
end $$;

revoke all on function public.reminder_dot_reopen_direct(uuid,integer,jsonb)
  from public,anon,authenticated,reminder_dot;
grant execute on function public.reminder_dot_reopen_direct(uuid,integer,jsonb) to authenticated;
commit;
