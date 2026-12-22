-- Ampliación incremental de recordatorios_compras.sql. Ejecutar después del esquema base.
-- Solo estructura: no reconstruye saldos históricos, no registra movimientos ni activa el flujo nuevo.
-- Los movimientos existentes conservan sus vínculos opcionales y permisos de escritura heredados.
-- Si se vuelve a ejecutar el esquema base, aplicar nuevamente esta ampliación de forma coordinada:
-- el esquema base redefine las políticas y comprobaciones de los destinos anteriores.

begin;

-- Claves compuestas para comprobar propietario, caso y responsabilidad de los nuevos vínculos.
-- Los UUID originales siguen siendo las claves primarias de los catálogos existentes.
create unique index if not exists reminder_cards_owner_id_uidx
  on public.reminder_credit_cards (owner_id, id);
create unique index if not exists reminder_accounts_owner_id_uidx
  on public.reminder_savings_accounts (owner_id, id);
create unique index if not exists reminder_cases_owner_id_uidx
  on public.reminder_shared_cases (owner_id, id);
create unique index if not exists reminder_participants_owner_case_id_uidx
  on public.reminder_case_participants (owner_id, case_id, id);
create unique index if not exists reminder_purchases_owner_case_id_uidx
  on public.reminder_shared_purchases (owner_id, case_id, id);
create unique index if not exists reminder_purchases_owner_case_card_uidx
  on public.reminder_shared_purchases (owner_id, case_id, id, card_id);
create unique index if not exists reminder_shares_owner_purchase_person_uidx
  on public.reminder_purchase_shares (owner_id, purchase_id, participant_id);
create unique index if not exists reminder_payments_owner_case_person_uidx
  on public.reminder_shared_payments (owner_id, case_id, participant_id, id);

-- Una misma clave puede ser usada por propietarios distintos, no dos veces por el mismo propietario.
-- Las futuras RPC compararán el contenido normalizado y devolverán el resultado de un reintento.
create table if not exists public.reminder_financial_operations (
  owner_id uuid not null references auth.users(id) on delete restrict,
  id uuid not null,
  operation_type text not null check (operation_type in (
    'receipt', 'distribution', 'card_payment', 'advance', 'reversal',
    'historical_reconstruction', 'legacy_write'
  )),
  request_hash text not null check (length(btrim(request_hash)) > 0),
  result jsonb not null default '{}'::jsonb,
  notes text not null default '',
  created_at timestamptz not null default now(),
  primary key (owner_id, id),
  check (operation_type <> 'reversal' or length(btrim(notes)) > 0)
);

-- numeric sin escala implícita: se rechazan fracciones de centavo en vez de redondearlas.
-- El límite coincide con numeric(12,2) de los aportes y destinos heredados.
create table if not exists public.reminder_payment_receipts (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete restrict,
  operation_id uuid not null,
  payer_name text not null check (length(btrim(payer_name)) > 0),
  account_id uuid not null,
  amount numeric not null check (amount > 0 and amount <= 9999999999.99 and amount = trunc(amount, 2)),
  received_at date not null,
  notes text not null default '',
  created_at timestamptz not null default now(),
  unique (owner_id, id),
  unique (owner_id, operation_id),
  unique (owner_id, id, account_id),
  foreign key (owner_id, operation_id)
    references public.reminder_financial_operations (owner_id, id) on delete restrict,
  foreign key (owner_id, account_id)
    references public.reminder_savings_accounts (owner_id, id) on delete restrict
);

-- La marca generada permite exigir coherencia de las nuevas filas sin imponer vínculos
-- retroactivos ni restricciones de borrado adicionales sobre aportes puramente heredados.
alter table public.reminder_shared_payments
  add column if not exists receipt_id uuid,
  add column if not exists operation_id uuid,
  add column if not exists financial_owner_id uuid generated always as (
    case when operation_id is not null then owner_id else null end
  ) stored;

alter table public.reminder_shared_payments
  drop constraint if exists reminder_payments_financial_shape_check,
  add constraint reminder_payments_financial_shape_check check (
    (operation_id is null and receipt_id is null)
    or (
      operation_id is not null
      and amount > 0 and amount <= 9999999999.99
      and (
        (route = 'account' and card_id is null and (receipt_id is null or account_id is not null))
        or (route = 'direct_card' and receipt_id is null and account_id is null and card_id is not null)
      )
    )
  ),
  drop constraint if exists reminder_payments_operation_fk,
  add constraint reminder_payments_operation_fk foreign key (owner_id, operation_id)
    references public.reminder_financial_operations (owner_id, id) on delete restrict,
  drop constraint if exists reminder_payments_receipt_fk,
  add constraint reminder_payments_receipt_fk foreign key (owner_id, receipt_id, account_id)
    references public.reminder_payment_receipts (owner_id, id, account_id) on delete restrict,
  drop constraint if exists reminder_payments_financial_case_fk,
  add constraint reminder_payments_financial_case_fk foreign key (financial_owner_id, case_id)
    references public.reminder_shared_cases (owner_id, id) on delete restrict,
  drop constraint if exists reminder_payments_financial_person_fk,
  add constraint reminder_payments_financial_person_fk foreign key (financial_owner_id, case_id, participant_id)
    references public.reminder_case_participants (owner_id, case_id, id) on delete restrict,
  drop constraint if exists reminder_payments_financial_account_fk,
  add constraint reminder_payments_financial_account_fk foreign key (financial_owner_id, account_id)
    references public.reminder_savings_accounts (owner_id, id) on delete restrict,
  drop constraint if exists reminder_payments_financial_card_fk,
  add constraint reminder_payments_financial_card_fk foreign key (financial_owner_id, card_id)
    references public.reminder_credit_cards (owner_id, id) on delete restrict;

-- Una aplicación representa cobertura del participante, nunca un abono real al emisor.
-- La compra compartida usa el número 1; el máximo y el orden de cuotas se validarán en las RPC.
create table if not exists public.reminder_obligation_applications (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete restrict,
  case_id uuid not null,
  payment_id uuid not null,
  purchase_id uuid not null,
  participant_id uuid not null,
  installment_number integer not null check (installment_number > 0),
  amount numeric not null check (amount > 0 and amount <= 9999999999.99 and amount = trunc(amount, 2)),
  operation_id uuid not null,
  origin text not null check (origin in ('historical_reconstructed', 'confirmed')),
  reversal_operation_id uuid,
  reversed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (owner_id, case_id, payment_id, purchase_id, participant_id, installment_number, id),
  check ((reversal_operation_id is null) = (reversed_at is null)),
  check (reversal_operation_id is null or reversal_operation_id <> operation_id),
  foreign key (owner_id, case_id) references public.reminder_shared_cases (owner_id, id) on delete restrict,
  foreign key (owner_id, case_id, participant_id)
    references public.reminder_case_participants (owner_id, case_id, id) on delete restrict,
  foreign key (owner_id, case_id, purchase_id)
    references public.reminder_shared_purchases (owner_id, case_id, id) on delete restrict,
  foreign key (owner_id, purchase_id, participant_id)
    references public.reminder_purchase_shares (owner_id, purchase_id, participant_id) on delete restrict,
  foreign key (owner_id, case_id, participant_id, payment_id)
    references public.reminder_shared_payments (owner_id, case_id, participant_id, id) on delete restrict,
  foreign key (owner_id, operation_id)
    references public.reminder_financial_operations (owner_id, id) on delete restrict,
  foreign key (owner_id, reversal_operation_id)
    references public.reminder_financial_operations (owner_id, id) on delete restrict
);

-- Los destinos conservan su significado anterior cuando source_type = 'legacy'.
-- Cada nuevo movimiento a TC identifica una obligación; una recuperación identifica además
-- el adelanto que repone. Un adelanto propio puede existir sin aporte de un participante.
alter table public.reminder_fund_allocations
  alter column payment_id drop not null,
  add column if not exists source_type text not null default 'legacy',
  add column if not exists operation_id uuid,
  add column if not exists purchase_id uuid,
  add column if not exists participant_id uuid,
  add column if not exists installment_number integer,
  add column if not exists obligation_application_id uuid,
  add column if not exists advance_card_application_id uuid,
  add column if not exists reversal_operation_id uuid,
  add column if not exists reversed_at timestamptz,
  add column if not exists financial_owner_id uuid generated always as (
    case when operation_id is not null then owner_id else null end
  ) stored,
  add column if not exists advance_source_type text generated always as (
    case when advance_card_application_id is not null then 'owner_advance'::text else null end
  ) stored;

alter table public.reminder_fund_allocations
  drop constraint if exists reminder_fund_allocations_destination_type_check,
  add constraint reminder_fund_allocations_destination_type_check check (destination_type in ('card', 'savings', 'other', 'recovery')),
  drop constraint if exists reminder_funds_financial_shape_check,
  add constraint reminder_funds_financial_shape_check check (
    (
      source_type = 'legacy' and payment_id is not null
      and destination_type in ('card', 'savings', 'other')
      and operation_id is null and purchase_id is null and participant_id is null
      and installment_number is null and obligation_application_id is null
      and advance_card_application_id is null and reversal_operation_id is null and reversed_at is null
    )
    or (
      source_type in ('payment', 'owner_advance') and operation_id is not null
      and purchase_id is not null and participant_id is not null
      and installment_number is not null and installment_number > 0
      and amount > 0 and amount <= 9999999999.99 and account_id is null
      and (
        (source_type = 'owner_advance' and destination_type = 'card' and payment_id is null
          and obligation_application_id is null and card_id is not null and advance_card_application_id is null)
        or (source_type = 'payment' and payment_id is not null and obligation_application_id is not null
          and (
            (destination_type = 'card' and card_id is not null and advance_card_application_id is null)
            or (destination_type = 'recovery' and card_id is null and advance_card_application_id is not null)
          ))
      )
    )
  ),
  drop constraint if exists reminder_funds_reversal_check,
  add constraint reminder_funds_reversal_check check (
    (reversal_operation_id is null and reversed_at is null)
    or (destination_type = 'recovery' and reversal_operation_id is not null
      and reversed_at is not null and reversal_operation_id <> operation_id)
  ),
  drop constraint if exists reminder_funds_operation_fk,
  add constraint reminder_funds_operation_fk foreign key (owner_id, operation_id)
    references public.reminder_financial_operations (owner_id, id) on delete restrict,
  drop constraint if exists reminder_funds_reversal_fk,
  add constraint reminder_funds_reversal_fk foreign key (owner_id, reversal_operation_id)
    references public.reminder_financial_operations (owner_id, id) on delete restrict,
  drop constraint if exists reminder_funds_financial_case_fk,
  add constraint reminder_funds_financial_case_fk foreign key (financial_owner_id, case_id)
    references public.reminder_shared_cases (owner_id, id) on delete restrict,
  drop constraint if exists reminder_funds_financial_card_fk,
  add constraint reminder_funds_financial_card_fk foreign key (financial_owner_id, card_id)
    references public.reminder_credit_cards (owner_id, id) on delete restrict,
  drop constraint if exists reminder_funds_purchase_fk,
  add constraint reminder_funds_purchase_fk foreign key (owner_id, case_id, purchase_id)
    references public.reminder_shared_purchases (owner_id, case_id, id) on delete restrict,
  drop constraint if exists reminder_funds_person_fk,
  add constraint reminder_funds_person_fk foreign key (owner_id, case_id, participant_id)
    references public.reminder_case_participants (owner_id, case_id, id) on delete restrict,
  drop constraint if exists reminder_funds_share_fk,
  add constraint reminder_funds_share_fk foreign key (owner_id, purchase_id, participant_id)
    references public.reminder_purchase_shares (owner_id, purchase_id, participant_id) on delete restrict,
  drop constraint if exists reminder_funds_purchase_card_fk,
  add constraint reminder_funds_purchase_card_fk foreign key (owner_id, case_id, purchase_id, card_id)
    references public.reminder_shared_purchases (owner_id, case_id, id, card_id) on delete restrict,
  drop constraint if exists reminder_funds_application_fk,
  add constraint reminder_funds_application_fk foreign key (
    owner_id, case_id, payment_id, purchase_id, participant_id, installment_number, obligation_application_id
  ) references public.reminder_obligation_applications (
    owner_id, case_id, payment_id, purchase_id, participant_id, installment_number, id
  ) on delete restrict;

create unique index if not exists reminder_funds_card_source_uidx
  on public.reminder_fund_allocations (owner_id, case_id, id, card_id, source_type, destination_type);
create unique index if not exists reminder_funds_payment_source_uidx
  on public.reminder_fund_allocations (owner_id, case_id, id, payment_id);
create unique index if not exists reminder_funds_obligation_source_uidx
  on public.reminder_fund_allocations (owner_id, case_id, id, purchase_id, participant_id, installment_number, source_type, operation_id);

-- Cobertura monetaria del emisor, independiente de la cobertura del participante.
-- Un destino histórico puede cubrir varias obligaciones reconstruidas. Cada destino nuevo
-- cubre una obligación específica y varios destinos pueden compartir una operación real.
create table if not exists public.reminder_card_applications (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete restrict,
  case_id uuid not null,
  fund_allocation_id uuid not null,
  payment_id uuid,
  purchase_id uuid not null,
  participant_id uuid not null,
  installment_number integer not null check (installment_number > 0),
  card_id uuid not null,
  amount numeric not null check (amount > 0 and amount <= 9999999999.99 and amount = trunc(amount, 2)),
  operation_id uuid not null,
  origin text not null check (origin in ('historical_reconstructed', 'confirmed')),
  source_type text not null check (source_type in ('legacy', 'payment', 'owner_advance')),
  destination_type text generated always as ('card'::text) stored,
  managed_source_type text generated always as (
    case when source_type <> 'legacy' then source_type else null end
  ) stored,
  created_at timestamptz not null default now(),
  unique (fund_allocation_id, purchase_id, participant_id, installment_number),
  unique (owner_id, case_id, purchase_id, participant_id, installment_number, id, source_type),
  check ((origin = 'historical_reconstructed' and source_type = 'legacy')
    or (origin = 'confirmed' and source_type in ('payment', 'owner_advance'))),
  check ((source_type = 'owner_advance' and payment_id is null)
    or (source_type in ('legacy', 'payment') and payment_id is not null)),
  foreign key (owner_id, case_id)
    references public.reminder_shared_cases (owner_id, id) on delete restrict,
  foreign key (owner_id, case_id, participant_id)
    references public.reminder_case_participants (owner_id, case_id, id) on delete restrict,
  foreign key (owner_id, case_id, purchase_id, card_id)
    references public.reminder_shared_purchases (owner_id, case_id, id, card_id) on delete restrict,
  foreign key (owner_id, card_id)
    references public.reminder_credit_cards (owner_id, id) on delete restrict,
  foreign key (owner_id, purchase_id, participant_id)
    references public.reminder_purchase_shares (owner_id, purchase_id, participant_id) on delete restrict,
  foreign key (owner_id, case_id, fund_allocation_id, card_id, source_type, destination_type)
    references public.reminder_fund_allocations (owner_id, case_id, id, card_id, source_type, destination_type) on delete restrict,
  foreign key (owner_id, case_id, fund_allocation_id, payment_id)
    references public.reminder_fund_allocations (owner_id, case_id, id, payment_id) on delete restrict,
  foreign key (owner_id, case_id, participant_id, payment_id)
    references public.reminder_shared_payments (owner_id, case_id, participant_id, id) on delete restrict,
  foreign key (owner_id, case_id, fund_allocation_id, purchase_id, participant_id, installment_number, managed_source_type, operation_id)
    references public.reminder_fund_allocations (owner_id, case_id, id, purchase_id, participant_id, installment_number, source_type, operation_id) on delete restrict,
  foreign key (owner_id, operation_id)
    references public.reminder_financial_operations (owner_id, id) on delete restrict
);

create unique index if not exists reminder_card_app_managed_fund_uidx
  on public.reminder_card_applications (fund_allocation_id) where source_type <> 'legacy';

-- La recuperación solo puede apuntar a un adelanto propio de la misma obligación.
-- Una recuperación no genera una fila en reminder_card_applications.
alter table public.reminder_fund_allocations
  drop constraint if exists reminder_funds_advance_fk,
  add constraint reminder_funds_advance_fk foreign key (
    owner_id, case_id, purchase_id, participant_id, installment_number, advance_card_application_id, advance_source_type
  ) references public.reminder_card_applications (
    owner_id, case_id, purchase_id, participant_id, installment_number, id, source_type
  ) on delete restrict;

create index if not exists reminder_receipts_owner_date_idx
  on public.reminder_payment_receipts (owner_id, received_at desc);
create index if not exists reminder_payments_receipt_idx
  on public.reminder_shared_payments (owner_id, receipt_id) where receipt_id is not null;
create index if not exists reminder_obligation_app_payment_idx
  on public.reminder_obligation_applications (payment_id);
create index if not exists reminder_obligation_app_target_idx
  on public.reminder_obligation_applications (owner_id, case_id, purchase_id, participant_id, installment_number);
create index if not exists reminder_card_app_target_idx
  on public.reminder_card_applications (owner_id, case_id, purchase_id, participant_id, installment_number);
create index if not exists reminder_funds_application_idx
  on public.reminder_fund_allocations (obligation_application_id) where obligation_application_id is not null;
create index if not exists reminder_funds_advance_idx
  on public.reminder_fund_allocations (advance_card_application_id) where advance_card_application_id is not null;

-- Las claves foráneas heredadas conservan sus cascadas y SET NULL para las filas antiguas.
-- Esta protección estructural impide que esas acciones eliminen o desvinculen una fila nueva
-- aunque todavía no tenga detalles asociados. No interviene en validaciones de saldos.
create or replace function public.reminder_protect_financial_history()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  if old.operation_id is not null then
    if tg_op = 'DELETE' then
      raise exception 'El movimiento financiero confirmado conserva su historial.' using errcode = '23503';
    end if;
    if old.account_id is distinct from new.account_id or old.card_id is distinct from new.card_id then
      raise exception 'La cuenta o tarjeta de un movimiento financiero confirmado debe conservarse.' using errcode = '23503';
    end if;
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

revoke all on function public.reminder_protect_financial_history() from public, anon, authenticated;

drop trigger if exists reminder_payments_protect_history on public.reminder_shared_payments;
create trigger reminder_payments_protect_history
  before delete or update of account_id, card_id on public.reminder_shared_payments
  for each row execute function public.reminder_protect_financial_history();
drop trigger if exists reminder_funds_protect_history on public.reminder_fund_allocations;
create trigger reminder_funds_protect_history
  before delete or update of account_id, card_id on public.reminder_fund_allocations
  for each row execute function public.reminder_protect_financial_history();

-- Las cuatro tablas nuevas solo admiten lectura propia desde el cliente autenticado.
-- Las operaciones transaccionales protegidas se incorporarán en un bloque posterior.
do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'reminder_financial_operations', 'reminder_payment_receipts',
    'reminder_obligation_applications', 'reminder_card_applications'
  ]
  loop
    execute format('alter table public.%I enable row level security', table_name);
    execute format('revoke all on table public.%I from public, anon, authenticated', table_name);
    execute format('grant select on table public.%I to authenticated', table_name);
    execute format('drop policy if exists %I on public.%I', table_name || '_select_own', table_name);
    execute format('create policy %I on public.%I for select to authenticated using ((select auth.uid()) = owner_id)', table_name || '_select_own', table_name);
  end loop;
end $$;

-- RLS de transición: el cliente conserva CRUD de las filas anteriores, pero no puede crear
-- ni cambiar movimientos gestionados, ni revertirlos directamente. Las lecturas siguen igual.
drop policy if exists reminder_shared_payments_insert_own on public.reminder_shared_payments;
create policy reminder_shared_payments_insert_own on public.reminder_shared_payments for insert to authenticated
  with check ((select auth.uid()) = owner_id and operation_id is null);
drop policy if exists reminder_shared_payments_update_own on public.reminder_shared_payments;
create policy reminder_shared_payments_update_own on public.reminder_shared_payments for update to authenticated
  using ((select auth.uid()) = owner_id and operation_id is null)
  with check ((select auth.uid()) = owner_id and operation_id is null);
drop policy if exists reminder_shared_payments_delete_own on public.reminder_shared_payments;
create policy reminder_shared_payments_delete_own on public.reminder_shared_payments for delete to authenticated
  using ((select auth.uid()) = owner_id and operation_id is null);

drop policy if exists reminder_fund_allocations_insert_own on public.reminder_fund_allocations;
create policy reminder_fund_allocations_insert_own on public.reminder_fund_allocations for insert to authenticated
  with check (
    (select auth.uid()) = owner_id and source_type = 'legacy'
    and exists (
      select 1 from public.reminder_shared_payments as payment
      where payment.id = reminder_fund_allocations.payment_id
        and payment.owner_id = reminder_fund_allocations.owner_id
        and payment.case_id = reminder_fund_allocations.case_id
        and payment.operation_id is null
    )
  );
drop policy if exists reminder_fund_allocations_update_own on public.reminder_fund_allocations;
create policy reminder_fund_allocations_update_own on public.reminder_fund_allocations for update to authenticated
  using ((select auth.uid()) = owner_id and source_type = 'legacy')
  with check (
    (select auth.uid()) = owner_id and source_type = 'legacy'
    and exists (
      select 1 from public.reminder_shared_payments as payment
      where payment.id = reminder_fund_allocations.payment_id
        and payment.owner_id = reminder_fund_allocations.owner_id
        and payment.case_id = reminder_fund_allocations.case_id
        and payment.operation_id is null
    )
  );
drop policy if exists reminder_fund_allocations_delete_own on public.reminder_fund_allocations;
create policy reminder_fund_allocations_delete_own on public.reminder_fund_allocations for delete to authenticated
  using ((select auth.uid()) = owner_id and source_type = 'legacy');

-- Los permisos de columna también impiden escribir los metadatos nuevos desde el cliente.
-- Se conservan las columnas que usa el esquema y formulario anteriores.
revoke insert, update, truncate on public.reminder_shared_payments, public.reminder_fund_allocations
  from public, anon, authenticated;
grant insert (id, owner_id, case_id, participant_id, amount, paid_at, method, route, account_id, card_id, notes, created_at),
  update (id, owner_id, case_id, participant_id, amount, paid_at, method, route, account_id, card_id, notes, created_at)
  on public.reminder_shared_payments to authenticated;
grant insert (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, account_id, notes, created_at),
  update (id, owner_id, case_id, payment_id, amount, allocated_at, destination_type, card_id, account_id, notes, created_at)
  on public.reminder_fund_allocations to authenticated;

-- Queda para las RPC: tipo de operación compatible con cada fila, importe recibido y
-- consumos acumulados, orden y límite de cuota, igualdad de coberturas y destinos, estados
-- de reversión, protección de cambios en calendarios y bloqueo transaccional común.
-- Las columnas heredadas numeric(12,2) almacenan centavos exactos, pero PostgreSQL redondea
-- al convertir la entrada; las RPC deberán rechazar fracciones antes de realizar esa conversión.

commit;
