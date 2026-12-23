-- Prueba de autenticación exclusivamente en un proyecto Supabase nuevo y descartable.
-- No ejecutar en el proyecto del portal. No instalar migraciones financieras en el proyecto remoto de prueba.
begin;
do $$
begin
 if exists(select 1 from pg_tables where schemaname='public') then
  raise exception 'La prueba exige un esquema public vacío; no es una migración del portal.';
 end if;
end $$;
create role dot_probe nologin noinherit nosuperuser nocreatedb nocreaterole nobypassrls;
grant dot_probe to authenticator;
grant usage on schema public to dot_probe;
create schema dot_probe_private;
revoke all on schema dot_probe_private from public,anon,authenticated,dot_probe;
create table dot_probe_private.identities (
 dot_id uuid primary key references auth.users(id),
 owner_id uuid not null references auth.users(id),
 active boolean not null default true,
 check(dot_id<>owner_id)
);
create table dot_probe_private.obligations (
 id uuid primary key default gen_random_uuid(),
 owner_id uuid not null references auth.users(id),
 label text not null,
 pending_cents bigint not null check(pending_cents>0)
);
create table dot_probe_private.proposals (
 id uuid primary key default gen_random_uuid(),
 owner_id uuid not null references auth.users(id),
 dot_id uuid not null references auth.users(id),
 obligation_id uuid not null references dot_probe_private.obligations(id),
 reference text not null,
 amount_cents bigint not null check(amount_cents>0),
 status text not null default 'pending' check(status in ('pending','approved')),
 unique(owner_id,reference)
);
alter table dot_probe_private.identities enable row level security;
alter table dot_probe_private.obligations enable row level security;
alter table dot_probe_private.proposals enable row level security;
revoke all on all tables in schema dot_probe_private from public,anon,authenticated,dot_probe;
-- Auth lee la lista privada; incluso una cuenta deshabilitada conserva el rol limitado.
grant usage on schema dot_probe_private to supabase_auth_admin;
grant select on dot_probe_private.identities to supabase_auth_admin;
create policy auth_hook_read on dot_probe_private.identities for select to supabase_auth_admin using(true);
create function public.dot_probe_access_token_hook(event jsonb) returns jsonb
language plpgsql stable set search_path=pg_catalog as $$
begin
 if exists(select 1 from dot_probe_private.identities where dot_id=(event->>'user_id')::uuid) then
  return jsonb_set(event,'{claims,role}',to_jsonb('dot_probe'::text));
 end if;
 return event;
end $$;
revoke all on function public.dot_probe_access_token_hook(jsonb) from public,anon,authenticated,dot_probe;
grant usage on schema public to supabase_auth_admin;
grant execute on function public.dot_probe_access_token_hook(jsonb) to supabase_auth_admin;

-- El propietario se obtiene del usuario autenticado y el vínculo privado, nunca de un parámetro de Dot.
create function public.dot_probe_obligations() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_owner uuid;
begin
 select owner_id into v_owner from dot_probe_private.identities where dot_id=auth.uid() and active;
 if v_owner is null then raise exception 'Conexión Dot no habilitada.' using errcode='42501'; end if;
 return (select coalesce(jsonb_agg(jsonb_build_object('obligation_id',id,'label',label,'pending_cents',pending_cents) order by id),'[]'::jsonb)
 from dot_probe_private.obligations where owner_id=v_owner);
end $$;
create function public.dot_probe_submit(p_reference text,p_obligation_id uuid,p_amount_cents bigint) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_owner uuid; v_row dot_probe_private.proposals%rowtype; v_reference text:=btrim(p_reference);
begin
 select owner_id into v_owner from dot_probe_private.identities where dot_id=auth.uid() and active;
 if v_owner is null then raise exception 'Conexión Dot no habilitada.' using errcode='42501'; end if;
 if v_reference is null or length(v_reference) not between 1 and 100 or p_amount_cents is null or p_amount_cents<=0 then
  raise exception 'Datos de prueba inválidos.' using errcode='22023'; end if;
 if not exists(select 1 from dot_probe_private.obligations where owner_id=v_owner and id=p_obligation_id and pending_cents>=p_amount_cents) then
  raise exception 'Obligación no disponible en esta prueba.' using errcode='42501'; end if;
 insert into dot_probe_private.proposals(owner_id,dot_id,obligation_id,reference,amount_cents)
 values(v_owner,auth.uid(),p_obligation_id,v_reference,p_amount_cents) on conflict(owner_id,reference) do nothing;
 select * into strict v_row from dot_probe_private.proposals where owner_id=v_owner and reference=v_reference;
 if v_row.dot_id<>auth.uid() or v_row.obligation_id<>p_obligation_id or v_row.amount_cents<>p_amount_cents then
  raise exception 'Referencia ya utilizada con datos diferentes.' using errcode='22023'; end if;
 return jsonb_build_object('proposal_id',v_row.id,'status',v_row.status,'reference',v_row.reference);
end $$;
create function public.dot_probe_owner_list() returns jsonb
language sql stable security definer set search_path=pg_catalog as $$
 select coalesce(jsonb_agg(jsonb_build_object('proposal_id',id,'reference',reference,'amount_cents',amount_cents,'status',status) order by id),'[]'::jsonb)
 from dot_probe_private.proposals where owner_id=auth.uid()
$$;
-- Solo simula la aprobación de una propuesta. No escribe ningún movimiento financiero.
create function public.dot_probe_owner_approve(p_proposal_id uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare v_row dot_probe_private.proposals%rowtype;
begin
 update dot_probe_private.proposals set status='approved' where id=p_proposal_id and owner_id=auth.uid() returning * into v_row;
 if not found then raise exception 'Propuesta ajena o inexistente.' using errcode='42501'; end if;
 return jsonb_build_object('proposal_id',v_row.id,'status',v_row.status);
end $$;
revoke all on function public.dot_probe_obligations(),public.dot_probe_submit(text,uuid,bigint),public.dot_probe_owner_list(),public.dot_probe_owner_approve(uuid) from public,anon,authenticated,dot_probe;
grant execute on function public.dot_probe_obligations(),public.dot_probe_submit(text,uuid,bigint) to dot_probe;
grant execute on function public.dot_probe_owner_list(),public.dot_probe_owner_approve(uuid) to authenticated;
commit;
