-- E2 / TEC-02: technický registr v databázi a potvrzený import technického Excelu.
-- Spec: docs/svj/09_IMPORT_TECHNICKEHO_EXCELU.md (oddíly 2–7), docs/svj/04_DATOVY_MODEL.md.
--
-- Tok: klient provede suchý import (src/features/technical-import/dryRun.ts) a pošle normalizované
-- řádky do stage_technical_import. Server je znovu validuje (klientovi nevěří), uloží protokol
-- a spočítá diff. commit_technical_import převezme výslovně vybrané řádky v jedné transakci,
-- revert_technical_import vrátí jen nedotčené návrhy vytvořené daným batchem.
-- Zápis do všech tabulek jde výhradně přes RPC.

-- ---------------------------------------------------------------------------
-- Delegace: nový rozsah 'technical' (správa technického registru a importu)
-- ---------------------------------------------------------------------------

alter table public.scoped_grants drop constraint scoped_grants_scope_check;
alter table public.scoped_grants add constraint scoped_grants_scope_check
  check (scope in ('news', 'intents', 'forms', 'settings', 'technical'));

create or replace function public.grant_scope(p_membership_id uuid, p_scope text, p_permission text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_m public.memberships%rowtype; v_uid uuid; v_id uuid;
begin
  select * into v_m from public.memberships where id = p_membership_id;
  if v_m.id is null then
    raise exception 'Členství nebylo nalezeno.' using errcode = 'PT404';
  end if;
  v_uid := app.require_board(v_m.organization_id);
  if p_scope is null or p_scope not in ('news', 'intents', 'forms', 'settings', 'technical')
     or p_permission is null or p_permission not in ('read', 'write', 'approve') then
    raise exception 'Neplatný rozsah delegace.' using errcode = 'PT422';
  end if;
  if v_m.status = 'ended' then
    raise exception 'Ukončenému členství nelze delegovat oprávnění.' using errcode = 'PT422';
  end if;
  insert into public.scoped_grants (organization_id, membership_id, scope, permission, granted_by)
  values (v_m.organization_id, v_m.id, p_scope, p_permission, v_uid)
  on conflict (membership_id, scope, permission) where revoked_at is null do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from public.scoped_grants
    where membership_id = v_m.id and scope = p_scope and permission = p_permission and revoked_at is null;
  end if;
  return v_id;
end $$;

-- ---------------------------------------------------------------------------
-- Tabulky
-- ---------------------------------------------------------------------------

create table public.import_batches (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id),
  source_sha256 text not null check (source_sha256 ~ '^[0-9a-f]{64}$'),
  mapping_version text not null check (mapping_version ~ '^[a-z0-9._-]{1,40}$'),
  file_name text check (file_name is null or length(file_name) <= 200),
  status text not null default 'staged' check (status in ('staged', 'committed', 'reverted', 'partially_reverted')),
  summary jsonb not null default '{}'::jsonb,
  commit_result jsonb,
  revert_result jsonb,
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  committed_by uuid references auth.users (id) on delete set null,
  committed_at timestamptz,
  reverted_by uuid references auth.users (id) on delete set null,
  reverted_at timestamptz,
  updated_at timestamptz not null default now(),
  row_version integer not null default 1,
  unique (organization_id, source_sha256, mapping_version),
  unique (organization_id, id)
);

create table public.import_rows (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  batch_id uuid not null,
  sheet text not null check (sheet in ('register', 'plan')),
  row_number integer not null check (row_number between 1 and 100000),
  kind text not null check (kind in ('asset', 'reserved', 'repair_action')),
  external_id text not null,
  row_hash text not null check (row_hash ~ '^[0-9a-f]{8,64}$'),
  raw jsonb not null,
  normalized jsonb not null,
  staged_diff text check (staged_diff in ('create', 'update', 'unchanged', 'conflict')),
  decision text not null default 'pending' check (decision in ('pending', 'selected', 'excluded', 'reserved')),
  result text check (result in ('created', 'updated', 'unchanged')),
  target_id uuid,
  unique (batch_id, sheet, row_number),
  unique (batch_id, kind, external_id),
  foreign key (organization_id, batch_id) references public.import_batches (organization_id, id) on delete cascade
);

create table public.technical_assets (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id),
  external_id text not null check (external_id ~ '^[A-Z]{1,3}-[0-9]{3}$'),
  area text check (area is null or length(area) <= 200),
  name text not null check (length(name) between 1 and 200),
  location_text text check (location_text is null or length(location_text) <= 500),
  criticality text check (criticality is null or criticality in ('high', 'medium', 'low')),
  record_state text not null default 'draft' check (record_state in ('draft', 'active', 'archived')),
  created_import_id uuid references public.import_batches (id) on delete set null,
  last_import_id uuid references public.import_batches (id) on delete set null,
  source_row_hash text,
  -- row_version po posledním importu; vyšší row_version = ruční změna po importu.
  import_row_version integer,
  last_imported_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  row_version integer not null default 1,
  unique (organization_id, external_id),
  unique (organization_id, id)
);

create table public.technical_assessments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  asset_id uuid not null,
  condition text check (condition is null or condition in ('A', 'B', 'C', 'D', 'E', 'unknown')),
  description text check (description is null or length(description) <= 5000),
  source_text text check (source_text is null or length(source_text) <= 2000),
  source_date date,
  physically_verified_on date,
  verifier_text text check (verifier_text is null or length(verifier_text) <= 200),
  knowledge_confidence text check (knowledge_confidence is null or knowledge_confidence in ('high', 'medium', 'low', 'unknown')),
  approval_state text not null check (approval_state in ('imported', 'draft', 'confirmed', 'superseded')),
  source_updated_on date,
  source_import_id uuid references public.import_batches (id) on delete set null,
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (organization_id, asset_id) references public.technical_assets (organization_id, id) on delete cascade
);
create unique index technical_assessments_one_imported on public.technical_assessments (asset_id) where approval_state = 'imported';

create table public.asset_followups (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  asset_id uuid not null,
  next_step text check (next_step is null or length(next_step) <= 2000),
  technical_priority text check (technical_priority is null or technical_priority in ('P1', 'P2', 'P3', 'P4', 'P5', 'monitor')),
  intervention_horizon text check (intervention_horizon is null or intervention_horizon in ('h0_1', 'h1_3', 'h3_5', 'h5_10', 'h10_plus', 'no_intervention', 'undetermined')),
  estimated_cost numeric(14, 2) check (estimated_cost is null or estimated_cost >= 0),
  estimate_confidence text check (estimate_confidence is null or estimate_confidence in ('high', 'medium', 'low', 'not_prepared')),
  responsible_text text check (responsible_text is null or length(responsible_text) <= 200),
  due_on date,
  technical_status text check (technical_status is null or technical_status in ('open', 'planned', 'ordered', 'in_progress', 'closed', 'monitor')),
  source_updated_on date,
  source_import_id uuid references public.import_batches (id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (organization_id, asset_id) references public.technical_assets (organization_id, id) on delete cascade
);

create table public.maintenance_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  asset_id uuid not null,
  intervention_summary text not null check (length(intervention_summary) between 1 and 2000),
  intervention_year integer check (intervention_year is null or intervention_year between 1800 and 2200),
  performed_on date,
  source_import_id uuid references public.import_batches (id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (organization_id, asset_id) references public.technical_assets (organization_id, id) on delete cascade
);

create table public.repair_actions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  external_id text not null check (length(external_id) between 1 and 40),
  asset_id uuid not null,
  title text not null check (length(title) between 1 and 300),
  reason text check (reason is null or length(reason) <= 2000),
  technical_priority text check (technical_priority is null or technical_priority in ('P1', 'P2', 'P3', 'P4', 'P5')),
  planned_year integer check (planned_year is null or planned_year between 1800 and 2200),
  estimated_cost numeric(14, 2) check (estimated_cost is null or estimated_cost >= 0),
  estimate_confidence text check (estimate_confidence is null or estimate_confidence in ('high', 'medium', 'low', 'not_prepared')),
  preparation_status text check (preparation_status is null or preparation_status in
    ('idea', 'investigate', 'design_quotes', 'for_approval', 'approved', 'ordered', 'in_progress', 'completed')),
  decision_text text check (decision_text is null or length(decision_text) <= 2000),
  responsible_text text check (responsible_text is null or length(responsible_text) <= 200),
  next_milestone text check (next_milestone is null or length(next_milestone) <= 500),
  milestone_due_on date,
  note text check (note is null or length(note) <= 2000),
  approval_state text not null default 'imported' check (approval_state in ('imported', 'draft', 'approved')),
  created_import_id uuid references public.import_batches (id) on delete set null,
  last_import_id uuid references public.import_batches (id) on delete set null,
  source_row_hash text,
  import_row_version integer,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  row_version integer not null default 1,
  unique (organization_id, external_id),
  foreign key (organization_id, asset_id) references public.technical_assets (organization_id, id) on delete cascade
);

-- ---------------------------------------------------------------------------
-- Triggery
-- ---------------------------------------------------------------------------

create trigger import_batches_updated_at before update on public.import_batches for each row execute function app.set_updated_at();
create trigger import_batches_row_version before update on public.import_batches for each row execute function app.bump_row_version();
create trigger import_batches_protect before update on public.import_batches
  for each row execute function app.protect_columns('id', 'organization_id', 'source_sha256', 'mapping_version', 'created_by', 'created_at');
create trigger import_batches_audit after insert or update or delete on public.import_batches
  for each row execute function app.audit_row('summary', 'commit_result', 'revert_result');

create trigger import_rows_protect before update on public.import_rows
  for each row execute function app.protect_columns('id', 'organization_id', 'batch_id', 'sheet', 'row_number', 'kind', 'external_id', 'row_hash', 'raw', 'normalized');

create trigger technical_assets_updated_at before update on public.technical_assets for each row execute function app.set_updated_at();
create trigger technical_assets_row_version before update on public.technical_assets for each row execute function app.bump_row_version();
create trigger technical_assets_protect before update on public.technical_assets
  for each row execute function app.protect_columns('id', 'organization_id', 'external_id', 'created_import_id', 'created_at');
create trigger technical_assets_audit after insert or update or delete on public.technical_assets
  for each row execute function app.audit_row();

create trigger repair_actions_updated_at before update on public.repair_actions for each row execute function app.set_updated_at();
create trigger repair_actions_row_version before update on public.repair_actions for each row execute function app.bump_row_version();
create trigger repair_actions_protect before update on public.repair_actions
  for each row execute function app.protect_columns('id', 'organization_id', 'external_id', 'created_import_id', 'created_at');
create trigger repair_actions_audit after insert or update or delete on public.repair_actions
  for each row execute function app.audit_row();

create trigger technical_assessments_audit after insert or update or delete on public.technical_assessments
  for each row execute function app.audit_row('description', 'verifier_text');

-- ---------------------------------------------------------------------------
-- RLS a granty: registr čtou aktivní členové SVJ, importní protokol (raw data) jen importéři.
-- ---------------------------------------------------------------------------

create or replace function app.can_import_technical(p_org uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.has_role(p_org, 'board') or app.has_grant(p_org, 'technical', 'write');
$$;

alter table public.import_batches enable row level security;
alter table public.import_rows enable row level security;
alter table public.technical_assets enable row level security;
alter table public.technical_assessments enable row level security;
alter table public.asset_followups enable row level security;
alter table public.maintenance_events enable row level security;
alter table public.repair_actions enable row level security;

revoke all on public.import_batches, public.import_rows, public.technical_assets, public.technical_assessments,
  public.asset_followups, public.maintenance_events, public.repair_actions from anon, authenticated;
grant select on public.import_batches, public.import_rows, public.technical_assets, public.technical_assessments,
  public.asset_followups, public.maintenance_events, public.repair_actions to authenticated;

create policy import_batches_importer_read on public.import_batches for select to authenticated
  using (app.can_import_technical(organization_id));
create policy import_rows_importer_read on public.import_rows for select to authenticated
  using (app.can_import_technical(organization_id));
create policy technical_assets_member_read on public.technical_assets for select to authenticated
  using (app.is_active_member(organization_id));
create policy technical_assessments_member_read on public.technical_assessments for select to authenticated
  using (app.is_active_member(organization_id));
create policy asset_followups_member_read on public.asset_followups for select to authenticated
  using (app.is_active_member(organization_id));
create policy maintenance_events_member_read on public.maintenance_events for select to authenticated
  using (app.is_active_member(organization_id));
create policy repair_actions_member_read on public.repair_actions for select to authenticated
  using (app.is_active_member(organization_id));

-- ---------------------------------------------------------------------------
-- Serverová validace normalizovaného řádku (zrcadlí dictionaries.ts; klientovi se nevěří)
-- ---------------------------------------------------------------------------

create or replace function app.tech_text(p_values jsonb, p_key text, p_max integer)
returns text language plpgsql immutable set search_path = '' as $$
declare v jsonb := p_values -> p_key; s text;
begin
  if v is null or jsonb_typeof(v) = 'null' then return null; end if;
  if jsonb_typeof(v) <> 'string' then
    raise exception 'Pole % musí být text.', p_key using errcode = 'PT422';
  end if;
  s := btrim(v #>> '{}');
  if s = '' then return null; end if;
  if length(s) > p_max then
    raise exception 'Pole % je delší než % znaků.', p_key, p_max using errcode = 'PT422';
  end if;
  return s;
end $$;

create or replace function app.tech_enum(p_values jsonb, p_key text, p_allowed text[])
returns text language plpgsql immutable set search_path = '' as $$
declare s text := app.tech_text(p_values, p_key, 40);
begin
  if s is not null and not (s = any (p_allowed)) then
    raise exception 'Neplatná hodnota pole %.', p_key using errcode = 'PT422';
  end if;
  return s;
end $$;

create or replace function app.tech_date(p_values jsonb, p_key text)
returns date language plpgsql immutable set search_path = '' as $$
declare s text := app.tech_text(p_values, p_key, 10); d date;
begin
  if s is null then return null; end if;
  if s !~ '^\d{4}-\d{2}-\d{2}$' then
    raise exception 'Pole % není datum RRRR-MM-DD.', p_key using errcode = 'PT422';
  end if;
  begin
    d := s::date;
  exception when others then
    raise exception 'Pole % není platné datum.', p_key using errcode = 'PT422';
  end;
  if to_char(d, 'YYYY-MM-DD') <> s then
    raise exception 'Pole % není platné datum.', p_key using errcode = 'PT422';
  end if;
  return d;
end $$;

create or replace function app.tech_number(p_values jsonb, p_key text, p_min numeric, p_max numeric, p_integer boolean)
returns numeric language plpgsql immutable set search_path = '' as $$
declare v jsonb := p_values -> p_key; n numeric;
begin
  if v is null or jsonb_typeof(v) = 'null' then return null; end if;
  if jsonb_typeof(v) <> 'number' then
    raise exception 'Pole % musí být číslo.', p_key using errcode = 'PT422';
  end if;
  n := (v #>> '{}')::numeric;
  if n < p_min or n > p_max or (p_integer and n <> trunc(n)) then
    raise exception 'Pole % je mimo povolený rozsah.', p_key using errcode = 'PT422';
  end if;
  return n;
end $$;

-- Vrátí kanonický normalizovaný návrh řádku, nebo vyvolá PT422.
create or replace function app.tech_validate_row(p_kind text, p_values jsonb)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare
  v_priority text[] := array['P1', 'P2', 'P3', 'P4', 'P5'];
  v_estimate text[] := array['high', 'medium', 'low', 'not_prepared'];
begin
  if p_values is null or jsonb_typeof(p_values) <> 'object' then
    raise exception 'Řádek nemá hodnoty.' using errcode = 'PT422';
  end if;
  if p_kind = 'asset' then
    if app.tech_text(p_values, 'name', 200) is null then
      raise exception 'Prvek nemá název.' using errcode = 'PT422';
    end if;
    return jsonb_strip_nulls(jsonb_build_object(
      'area', app.tech_text(p_values, 'area', 200),
      'name', app.tech_text(p_values, 'name', 200),
      'location_text', app.tech_text(p_values, 'location_text', 500),
      'criticality', app.tech_enum(p_values, 'criticality', array['high', 'medium', 'low']),
      'condition', app.tech_enum(p_values, 'condition', array['A', 'B', 'C', 'D', 'E', 'unknown']),
      'description', app.tech_text(p_values, 'description', 5000),
      'source_text', app.tech_text(p_values, 'source_text', 2000),
      'source_date', app.tech_date(p_values, 'source_date'),
      'physically_verified_on', app.tech_date(p_values, 'physically_verified_on'),
      'verifier_text', app.tech_text(p_values, 'verifier_text', 200),
      'knowledge_confidence', app.tech_enum(p_values, 'knowledge_confidence', array['high', 'medium', 'low', 'unknown']),
      'intervention_summary', app.tech_text(p_values, 'intervention_summary', 2000),
      'intervention_year', app.tech_number(p_values, 'intervention_year', 1800, 2200, true),
      'next_step', app.tech_text(p_values, 'next_step', 2000),
      'technical_priority', app.tech_enum(p_values, 'technical_priority', v_priority || array['monitor']),
      'intervention_horizon', app.tech_enum(p_values, 'intervention_horizon',
        array['h0_1', 'h1_3', 'h3_5', 'h5_10', 'h10_plus', 'no_intervention', 'undetermined']),
      'estimated_cost', app.tech_number(p_values, 'estimated_cost', 0, 999999999999, false),
      'estimate_confidence', app.tech_enum(p_values, 'estimate_confidence', v_estimate),
      'responsible_text', app.tech_text(p_values, 'responsible_text', 200),
      'due_on', app.tech_date(p_values, 'due_on'),
      'technical_status', app.tech_enum(p_values, 'technical_status', array['open', 'planned', 'ordered', 'in_progress', 'closed', 'monitor']),
      'source_updated_on', app.tech_date(p_values, 'source_updated_on')
    ));
  elsif p_kind = 'repair_action' then
    if app.tech_text(p_values, 'title', 300) is null then
      raise exception 'Akce nemá název.' using errcode = 'PT422';
    end if;
    if app.tech_text(p_values, 'asset_external_id', 10) is null then
      raise exception 'Akce nemá ID prvku.' using errcode = 'PT422';
    end if;
    return jsonb_strip_nulls(jsonb_build_object(
      'asset_external_id', app.tech_text(p_values, 'asset_external_id', 10),
      'title', app.tech_text(p_values, 'title', 300),
      'reason', app.tech_text(p_values, 'reason', 2000),
      'technical_priority', app.tech_enum(p_values, 'technical_priority', v_priority),
      'planned_year', app.tech_number(p_values, 'planned_year', 1800, 2200, true),
      'estimated_cost', app.tech_number(p_values, 'estimated_cost', 0, 999999999999, false),
      'estimate_confidence', app.tech_enum(p_values, 'estimate_confidence', v_estimate),
      'preparation_status', app.tech_enum(p_values, 'preparation_status',
        array['idea', 'investigate', 'design_quotes', 'for_approval', 'approved', 'ordered', 'in_progress', 'completed']),
      'decision_text', app.tech_text(p_values, 'decision_text', 2000),
      'responsible_text', app.tech_text(p_values, 'responsible_text', 200),
      'next_milestone', app.tech_text(p_values, 'next_milestone', 500),
      'milestone_due_on', app.tech_date(p_values, 'milestone_due_on'),
      'note', app.tech_text(p_values, 'note', 2000)
    ));
  elsif p_kind = 'reserved' then
    return '{}'::jsonb;
  end if;
  raise exception 'Neplatný druh řádku.' using errcode = 'PT422';
end $$;

-- Byl prvek po posledním importu ručně změněn (prvek sám nebo neimportované hodnocení)?
create or replace function app.tech_asset_modified(p_asset public.technical_assets)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_asset.import_row_version is null
      or p_asset.row_version <> p_asset.import_row_version
      or exists (
        select 1 from public.technical_assessments a
        where a.asset_id = p_asset.id and a.approval_state in ('draft', 'confirmed')
          and a.created_at >= coalesce(p_asset.last_imported_at, '-infinity'::timestamptz)
      );
$$;

create or replace function app.tech_diff(p_org uuid, p_kind text, p_external_id text, p_row_hash text)
returns text language plpgsql stable security definer set search_path = '' as $$
declare v_a public.technical_assets%rowtype; v_r public.repair_actions%rowtype;
begin
  if p_kind = 'asset' then
    select * into v_a from public.technical_assets where organization_id = p_org and external_id = p_external_id;
    if v_a.id is null then return 'create'; end if;
    if v_a.source_row_hash = p_row_hash then return 'unchanged'; end if;
    if app.tech_asset_modified(v_a) then return 'conflict'; end if;
    return 'update';
  elsif p_kind = 'repair_action' then
    select * into v_r from public.repair_actions where organization_id = p_org and external_id = p_external_id;
    if v_r.id is null then return 'create'; end if;
    if v_r.source_row_hash = p_row_hash then return 'unchanged'; end if;
    if v_r.import_row_version is null or v_r.row_version <> v_r.import_row_version then return 'conflict'; end if;
    return 'update';
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- RPC: staging (suchý import uložený do protokolu, žádný doménový zápis)
-- ---------------------------------------------------------------------------

create or replace function public.stage_technical_import(
  p_organization_id uuid, p_source_sha256 text, p_mapping_version text, p_file_name text, p_rows jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := app.require_user();
  v_batch public.import_batches%rowtype;
  v_row jsonb;
  v_kind text;
  v_sheet text;
  v_ext text;
  v_hash text;
  v_rownum integer;
  v_norm jsonb;
  v_count integer;
  v_fingerprint text;
  v_existing_fp text;
  v_asset_ids text[] := '{}';
  v_reserved_ids text[] := '{}';
  v_ref text;
begin
  if not app.can_import_technical(p_organization_id) then
    raise exception 'Import technického registru vyžaduje výbor nebo delegaci technical:write.' using errcode = 'PT403';
  end if;
  if p_source_sha256 is null or p_source_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'Neplatný SHA-256 zdroje.' using errcode = 'PT422';
  end if;
  if p_mapping_version is null or p_mapping_version !~ '^[a-z0-9._-]{1,40}$' then
    raise exception 'Neplatná verze mapování.' using errcode = 'PT422';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'Řádky importu chybí.' using errcode = 'PT422';
  end if;
  v_count := jsonb_array_length(p_rows);
  if v_count = 0 or v_count > 2000 then
    raise exception 'Import musí mít 1 až 2000 řádků.' using errcode = 'PT422';
  end if;
  if length(p_rows::text) > 5000000 then
    raise exception 'Import je příliš velký.' using errcode = 'PT422';
  end if;

  -- Stejný zdroj a mapování už byly nahrány: vrátit existující batch (idempotence i souběh).
  perform pg_advisory_xact_lock(hashtext('technical_import:' || p_organization_id::text));
  select * into v_batch from public.import_batches
  where organization_id = p_organization_id and source_sha256 = p_source_sha256 and mapping_version = p_mapping_version;
  if v_batch.id is not null then
    select string_agg(kind || ':' || external_id || ':' || row_hash, '|' order by sheet desc, row_number)
      into v_existing_fp from public.import_rows where batch_id = v_batch.id;
    -- Otisk obsahu: stejný zdroj + mapování musí poslat stejné řádky.
    select string_agg(coalesce(r ->> 'kind', '') || ':' || coalesce(r ->> 'external_id', '') || ':' || coalesce(r ->> 'row_hash', ''), '|'
        order by (case when r ->> 'sheet' = 'register' then 0 else 1 end), (r ->> 'row')::integer)
      into v_fingerprint from jsonb_array_elements(p_rows) as t(r);
    if v_fingerprint is distinct from v_existing_fp then
      raise exception 'Stejný zdroj byl už nahrán s jiným obsahem řádků.' using errcode = 'PT409';
    end if;
    return jsonb_build_object('batch_id', v_batch.id, 'status', v_batch.status, 'duplicate', true,
      'row_version', v_batch.row_version, 'summary', v_batch.summary);
  end if;

  perform app.enforce_rate_limit('technical_import', 20, interval '1 hour');

  insert into public.import_batches (organization_id, source_sha256, mapping_version, file_name, created_by)
  values (p_organization_id, p_source_sha256, p_mapping_version, nullif(btrim(coalesce(p_file_name, '')), ''), v_uid)
  returning * into v_batch;

  for v_row in select * from jsonb_array_elements(p_rows) loop
    v_kind := v_row ->> 'kind';
    v_sheet := v_row ->> 'sheet';
    v_ext := btrim(coalesce(v_row ->> 'external_id', ''));
    v_hash := v_row ->> 'row_hash';
    if jsonb_typeof(v_row -> 'row') <> 'number' then
      raise exception 'Řádek nemá číslo.' using errcode = 'PT422';
    end if;
    v_rownum := (v_row ->> 'row')::integer;
    if v_kind is null or v_kind not in ('asset', 'reserved', 'repair_action')
       or v_sheet is distinct from (case when v_kind = 'repair_action' then 'plan' else 'register' end) then
      raise exception 'Řádek %: neplatný druh nebo list.', v_rownum using errcode = 'PT422';
    end if;
    if v_kind in ('asset', 'reserved') and v_ext !~ '^[A-Z]{1,3}-[0-9]{3}$' then
      raise exception 'Řádek %: neplatné ID prvku.', v_rownum using errcode = 'PT422';
    end if;
    if v_kind = 'repair_action' and length(v_ext) not between 1 and 40 then
      raise exception 'Řádek %: neplatné ID akce.', v_rownum using errcode = 'PT422';
    end if;
    if v_hash is null or v_hash !~ '^[0-9a-f]{8,64}$' then
      raise exception 'Řádek %: neplatný otisk řádku.', v_rownum using errcode = 'PT422';
    end if;
    if jsonb_typeof(v_row -> 'raw') is distinct from 'object' then
      raise exception 'Řádek %: chybí původní hodnoty.', v_rownum using errcode = 'PT422';
    end if;
    begin
      v_norm := app.tech_validate_row(v_kind, v_row -> 'values');
    exception when sqlstate 'PT422' then
      raise exception 'Řádek %: %', v_rownum, sqlerrm using errcode = 'PT422';
    end;
    if v_kind = 'asset' then v_asset_ids := v_asset_ids || v_ext; end if;
    if v_kind = 'reserved' then v_reserved_ids := v_reserved_ids || v_ext; end if;

    begin
      insert into public.import_rows (organization_id, batch_id, sheet, row_number, kind, external_id, row_hash, raw, normalized, staged_diff, decision)
      values (p_organization_id, v_batch.id, v_sheet, v_rownum, v_kind, v_ext, v_hash, v_row -> 'raw', v_norm,
        app.tech_diff(p_organization_id, v_kind, v_ext, v_hash),
        case when v_kind = 'reserved' then 'reserved' else 'pending' end);
    exception when unique_violation then
      raise exception 'Řádek %: duplicitní ID % nebo číslo řádku.', v_rownum, v_ext using errcode = 'PT422';
    end;
  end loop;

  if exists (select 1 from unnest(v_asset_ids) a where a = any (v_reserved_ids)) then
    raise exception 'ID je současně prvek i rezerva.' using errcode = 'PT422';
  end if;
  -- Akce musí odkazovat na prvek v tomto importu nebo na existující prvek SVJ; rezerva není prvek.
  for v_ref, v_rownum in
    select normalized ->> 'asset_external_id', row_number from public.import_rows
    where batch_id = v_batch.id and kind = 'repair_action'
  loop
    if not (v_ref = any (v_asset_ids))
       and not exists (select 1 from public.technical_assets where organization_id = p_organization_id and external_id = v_ref) then
      raise exception 'Akce na řádku % odkazuje na neexistující prvek %.', v_rownum, v_ref using errcode = 'PT422';
    end if;
  end loop;

  update public.import_batches set summary = (
    select jsonb_build_object(
      'identifiers', count(*) filter (where kind in ('asset', 'reserved')),
      'named_assets', count(*) filter (where kind = 'asset'),
      'reserved', count(*) filter (where kind = 'reserved'),
      'repair_actions', count(*) filter (where kind = 'repair_action'),
      'explicit_unknown_condition', count(*) filter (where kind = 'asset' and normalized ->> 'condition' = 'unknown'),
      'missing_condition', count(*) filter (where kind = 'asset' and normalized ->> 'condition' is null),
      'filled_estimates', count(*) filter (where normalized ? 'estimated_cost'),
      'diff', jsonb_build_object(
        'create', count(*) filter (where staged_diff = 'create'),
        'update', count(*) filter (where staged_diff = 'update'),
        'unchanged', count(*) filter (where staged_diff = 'unchanged'),
        'conflict', count(*) filter (where staged_diff = 'conflict')))
    from public.import_rows where batch_id = v_batch.id)
  where id = v_batch.id
  returning * into v_batch;

  perform app.log_event(p_organization_id, 'technical_import.staged', 'import_batch', v_batch.id::text,
    jsonb_build_object('rows', v_count, 'mapping_version', p_mapping_version));

  return jsonb_build_object('batch_id', v_batch.id, 'status', v_batch.status, 'duplicate', false,
    'row_version', v_batch.row_version, 'summary', v_batch.summary);
end $$;

-- ---------------------------------------------------------------------------
-- RPC: potvrzení vybraných řádků (jedna transakce, idempotentní)
-- ---------------------------------------------------------------------------

create or replace function app.tech_insert_children(p_org uuid, p_asset uuid, p_batch uuid, p_n jsonb, p_uid uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  -- Importované hodnocení je návrh (imported), nikdy potvrzené A–E. Předchozí importované se nahradí.
  update public.technical_assessments set approval_state = 'superseded'
  where asset_id = p_asset and approval_state = 'imported';
  insert into public.technical_assessments (organization_id, asset_id, condition, description, source_text, source_date,
    physically_verified_on, verifier_text, knowledge_confidence, approval_state, source_updated_on, source_import_id, created_by)
  values (p_org, p_asset, p_n ->> 'condition', p_n ->> 'description', p_n ->> 'source_text', (p_n ->> 'source_date')::date,
    (p_n ->> 'physically_verified_on')::date, p_n ->> 'verifier_text', p_n ->> 'knowledge_confidence', 'imported',
    (p_n ->> 'source_updated_on')::date, p_batch, p_uid);

  -- Krok ověření jen pro skutečně vyplněný obsah; žádné prázdné úkoly s vymyšleným termínem.
  if p_n ?| array['next_step', 'technical_priority', 'intervention_horizon', 'estimated_cost', 'estimate_confidence',
                  'responsible_text', 'due_on', 'technical_status'] then
    insert into public.asset_followups (organization_id, asset_id, next_step, technical_priority, intervention_horizon,
      estimated_cost, estimate_confidence, responsible_text, due_on, technical_status, source_updated_on, source_import_id)
    values (p_org, p_asset, p_n ->> 'next_step', p_n ->> 'technical_priority', p_n ->> 'intervention_horizon',
      (p_n ->> 'estimated_cost')::numeric, p_n ->> 'estimate_confidence', p_n ->> 'responsible_text', (p_n ->> 'due_on')::date,
      p_n ->> 'technical_status', (p_n ->> 'source_updated_on')::date, p_batch);
  end if;

  -- Zásah jen s věcným popisem; samotný rok událost nezaloží a datum se nevymýšlí.
  if p_n ? 'intervention_summary' then
    insert into public.maintenance_events (organization_id, asset_id, intervention_summary, intervention_year, source_import_id)
    values (p_org, p_asset, p_n ->> 'intervention_summary', (p_n ->> 'intervention_year')::integer, p_batch);
  end if;
end $$;

create or replace function public.commit_technical_import(p_batch_id uuid, p_selected text[], p_expected_row_version integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := app.require_user();
  v_batch public.import_batches%rowtype;
  v_r public.import_rows%rowtype;
  v_diff text;
  v_asset_id uuid;
  v_action_id uuid;
  v_n jsonb;
  v_created text[] := '{}';
  v_updated text[] := '{}';
  v_unchanged text[] := '{}';
  v_excluded text[] := '{}';
  v_result jsonb;
  v_sel text;
begin
  select * into v_batch from public.import_batches where id = p_batch_id for update;
  if v_batch.id is null or not app.can_import_technical(v_batch.organization_id) then
    raise exception 'Import nebyl nalezen.' using errcode = 'PT404';
  end if;
  -- Opakované potvrzení (i souběžné, které čekalo na zámek) vrátí původní výsledek.
  if v_batch.status <> 'staged' then
    if v_batch.status = 'committed' then
      return v_batch.commit_result || jsonb_build_object('duplicate', true);
    end if;
    raise exception 'Import je ve stavu % a nelze jej potvrdit.', v_batch.status using errcode = 'PT409';
  end if;
  if p_expected_row_version is distinct from v_batch.row_version then
    raise exception 'Import byl mezitím změněn.' using errcode = 'PT409';
  end if;
  if p_selected is null then
    raise exception 'Chybí výběr řádků k převzetí.' using errcode = 'PT422';
  end if;
  foreach v_sel in array p_selected loop
    if not exists (select 1 from public.import_rows where batch_id = p_batch_id and external_id = v_sel and kind in ('asset', 'repair_action')) then
      raise exception 'Vybraný řádek % v importu není nebo je rezerva.', v_sel using errcode = 'PT422';
    end if;
  end loop;

  perform pg_advisory_xact_lock(hashtext('technical_import:' || v_batch.organization_id::text));

  -- Prvky
  for v_r in select * from public.import_rows where batch_id = p_batch_id and kind = 'asset' order by row_number loop
    if not (v_r.external_id = any (p_selected)) then
      update public.import_rows set decision = 'excluded' where id = v_r.id;
      v_excluded := v_excluded || v_r.external_id;
      continue;
    end if;
    -- Diff se počítá znovu pod zámkem: stav se mohl od stagingu změnit.
    v_diff := app.tech_diff(v_batch.organization_id, 'asset', v_r.external_id, v_r.row_hash);
    if v_diff = 'conflict' then
      raise exception 'Prvek % byl po importu ručně změněn; konflikt je nutné vyřešit.', v_r.external_id using errcode = 'PT409';
    end if;
    v_n := v_r.normalized;
    if v_diff = 'create' then
      insert into public.technical_assets (organization_id, external_id, area, name, location_text, criticality,
        created_import_id, last_import_id, source_row_hash, import_row_version, last_imported_at)
      values (v_batch.organization_id, v_r.external_id, v_n ->> 'area', v_n ->> 'name', v_n ->> 'location_text', v_n ->> 'criticality',
        p_batch_id, p_batch_id, v_r.row_hash, 1, now())
      returning id into v_asset_id;
      perform app.tech_insert_children(v_batch.organization_id, v_asset_id, p_batch_id, v_n, v_uid);
      v_created := v_created || v_r.external_id;
      update public.import_rows set decision = 'selected', result = 'created', target_id = v_asset_id where id = v_r.id;
    elsif v_diff = 'update' then
      update public.technical_assets set area = v_n ->> 'area', name = v_n ->> 'name', location_text = v_n ->> 'location_text',
        criticality = v_n ->> 'criticality', last_import_id = p_batch_id, source_row_hash = v_r.row_hash,
        import_row_version = row_version + 1, last_imported_at = now()
      where organization_id = v_batch.organization_id and external_id = v_r.external_id
      returning id into v_asset_id;
      perform app.tech_insert_children(v_batch.organization_id, v_asset_id, p_batch_id, v_n, v_uid);
      v_updated := v_updated || v_r.external_id;
      update public.import_rows set decision = 'selected', result = 'updated', target_id = v_asset_id where id = v_r.id;
    else
      select id into v_asset_id from public.technical_assets where organization_id = v_batch.organization_id and external_id = v_r.external_id;
      v_unchanged := v_unchanged || v_r.external_id;
      update public.import_rows set decision = 'selected', result = 'unchanged', target_id = v_asset_id where id = v_r.id;
    end if;
  end loop;

  -- Akce plánu oprav
  for v_r in select * from public.import_rows where batch_id = p_batch_id and kind = 'repair_action' order by row_number loop
    if not (v_r.external_id = any (p_selected)) then
      update public.import_rows set decision = 'excluded' where id = v_r.id;
      v_excluded := v_excluded || v_r.external_id;
      continue;
    end if;
    v_n := v_r.normalized;
    select id into v_asset_id from public.technical_assets
    where organization_id = v_batch.organization_id and external_id = v_n ->> 'asset_external_id';
    if v_asset_id is null then
      raise exception 'Akce % odkazuje na prvek %, který nebyl převzat.', v_r.external_id, v_n ->> 'asset_external_id' using errcode = 'PT422';
    end if;
    v_diff := app.tech_diff(v_batch.organization_id, 'repair_action', v_r.external_id, v_r.row_hash);
    if v_diff = 'conflict' then
      raise exception 'Akce % byla po importu ručně změněna; konflikt je nutné vyřešit.', v_r.external_id using errcode = 'PT409';
    elsif v_diff = 'create' then
      insert into public.repair_actions (organization_id, external_id, asset_id, title, reason, technical_priority, planned_year,
        estimated_cost, estimate_confidence, preparation_status, decision_text, responsible_text, next_milestone, milestone_due_on, note,
        created_import_id, last_import_id, source_row_hash, import_row_version)
      values (v_batch.organization_id, v_r.external_id, v_asset_id, v_n ->> 'title', v_n ->> 'reason', v_n ->> 'technical_priority',
        (v_n ->> 'planned_year')::integer, (v_n ->> 'estimated_cost')::numeric, v_n ->> 'estimate_confidence', v_n ->> 'preparation_status',
        v_n ->> 'decision_text', v_n ->> 'responsible_text', v_n ->> 'next_milestone', (v_n ->> 'milestone_due_on')::date, v_n ->> 'note',
        p_batch_id, p_batch_id, v_r.row_hash, 1)
      returning id into v_action_id;
      v_created := v_created || v_r.external_id;
      update public.import_rows set decision = 'selected', result = 'created', target_id = v_action_id where id = v_r.id;
    elsif v_diff = 'update' then
      update public.repair_actions set asset_id = v_asset_id, title = v_n ->> 'title', reason = v_n ->> 'reason',
        technical_priority = v_n ->> 'technical_priority', planned_year = (v_n ->> 'planned_year')::integer,
        estimated_cost = (v_n ->> 'estimated_cost')::numeric, estimate_confidence = v_n ->> 'estimate_confidence',
        preparation_status = v_n ->> 'preparation_status', decision_text = v_n ->> 'decision_text',
        responsible_text = v_n ->> 'responsible_text', next_milestone = v_n ->> 'next_milestone',
        milestone_due_on = (v_n ->> 'milestone_due_on')::date, note = v_n ->> 'note',
        last_import_id = p_batch_id, source_row_hash = v_r.row_hash, import_row_version = row_version + 1
      where organization_id = v_batch.organization_id and external_id = v_r.external_id
      returning id into v_action_id;
      v_updated := v_updated || v_r.external_id;
      update public.import_rows set decision = 'selected', result = 'updated', target_id = v_action_id where id = v_r.id;
    else
      v_unchanged := v_unchanged || v_r.external_id;
      update public.import_rows set decision = 'selected', result = 'unchanged' where id = v_r.id;
    end if;
  end loop;

  v_result := jsonb_build_object(
    'batch_id', p_batch_id,
    'created', to_jsonb(v_created), 'updated', to_jsonb(v_updated), 'unchanged', to_jsonb(v_unchanged),
    'excluded', to_jsonb(v_excluded),
    'reserved', coalesce((select jsonb_agg(external_id order by row_number) from public.import_rows
                          where batch_id = p_batch_id and kind = 'reserved'), '[]'::jsonb));
  update public.import_batches set status = 'committed', commit_result = v_result, committed_by = v_uid, committed_at = now()
  where id = p_batch_id;
  perform app.log_event(v_batch.organization_id, 'technical_import.committed', 'import_batch', p_batch_id::text,
    jsonb_build_object('created', cardinality(v_created), 'updated', cardinality(v_updated),
      'unchanged', cardinality(v_unchanged), 'excluded', cardinality(v_excluded)));
  return v_result || jsonb_build_object('duplicate', false);
end $$;

-- ---------------------------------------------------------------------------
-- RPC: návrat importu — jen nedotčené objekty vytvořené tímto batchem; nic kaskádou navíc
-- ---------------------------------------------------------------------------

create or replace function public.revert_technical_import(p_batch_id uuid, p_expected_row_version integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := app.require_user();
  v_batch public.import_batches%rowtype;
  v_a public.technical_assets%rowtype;
  v_ra public.repair_actions%rowtype;
  v_reverted text[] := '{}';
  v_kept jsonb := '[]'::jsonb;
  v_result jsonb;
begin
  select * into v_batch from public.import_batches where id = p_batch_id for update;
  if v_batch.id is null or not app.can_import_technical(v_batch.organization_id) then
    raise exception 'Import nebyl nalezen.' using errcode = 'PT404';
  end if;
  if v_batch.status <> 'committed' then
    raise exception 'Vrátit lze jen potvrzený import.' using errcode = 'PT409';
  end if;
  if p_expected_row_version is distinct from v_batch.row_version then
    raise exception 'Import byl mezitím změněn.' using errcode = 'PT409';
  end if;
  perform pg_advisory_xact_lock(hashtext('technical_import:' || v_batch.organization_id::text));

  -- Akce vytvořené batchem, které nikdo nezměnil.
  for v_ra in select * from public.repair_actions where created_import_id = p_batch_id order by external_id loop
    if v_ra.last_import_id = p_batch_id and v_ra.row_version = v_ra.import_row_version then
      delete from public.repair_actions where id = v_ra.id;
      v_reverted := v_reverted || v_ra.external_id;
    else
      v_kept := v_kept || jsonb_build_object('external_id', v_ra.external_id, 'reason', 'akce byla po importu změněna');
    end if;
  end loop;

  for v_a in select * from public.technical_assets where created_import_id = p_batch_id order by external_id loop
    if v_a.last_import_id is distinct from p_batch_id or app.tech_asset_modified(v_a) then
      v_kept := v_kept || jsonb_build_object('external_id', v_a.external_id, 'reason', 'prvek byl po importu změněn');
    elsif exists (select 1 from public.repair_actions where asset_id = v_a.id)
       or exists (select 1 from public.technical_assessments where asset_id = v_a.id and source_import_id is distinct from p_batch_id)
       or exists (select 1 from public.asset_followups where asset_id = v_a.id and source_import_id is distinct from p_batch_id)
       or exists (select 1 from public.maintenance_events where asset_id = v_a.id and source_import_id is distinct from p_batch_id)
       or exists (select 1 from public.requests where organization_id = v_a.organization_id and asset_ref = v_a.external_id) then
      v_kept := v_kept || jsonb_build_object('external_id', v_a.external_id, 'reason', 'na prvek navazují další záznamy');
    else
      delete from public.technical_assets where id = v_a.id;
      v_reverted := v_reverted || v_a.external_id;
    end if;
  end loop;

  -- Aktualizace existujících prvků se nevrací automaticky (vyžaduje kompenzační změnu člověkem).
  v_kept := v_kept || coalesce((
    select jsonb_agg(jsonb_build_object('external_id', external_id, 'reason', 'aktualizace existujícího záznamu se automaticky nevrací')
      order by row_number)
    from public.import_rows where batch_id = p_batch_id and result = 'updated'), '[]'::jsonb);

  v_result := jsonb_build_object('batch_id', p_batch_id, 'reverted', to_jsonb(v_reverted), 'not_reverted', v_kept);
  update public.import_batches set
    status = case when jsonb_array_length(v_kept) = 0 then 'reverted' else 'partially_reverted' end,
    revert_result = v_result, reverted_by = v_uid, reverted_at = now()
  where id = p_batch_id;
  perform app.log_event(v_batch.organization_id, 'technical_import.reverted', 'import_batch', p_batch_id::text,
    jsonb_build_object('reverted', cardinality(v_reverted), 'not_reverted', jsonb_array_length(v_kept)));
  return v_result;
end $$;

revoke all on function public.stage_technical_import(uuid, text, text, text, jsonb) from public, anon;
revoke all on function public.commit_technical_import(uuid, text[], integer) from public, anon;
revoke all on function public.revert_technical_import(uuid, integer) from public, anon;
grant execute on function public.stage_technical_import(uuid, text, text, text, jsonb) to authenticated;
grant execute on function public.commit_technical_import(uuid, text[], integer) to authenticated;
grant execute on function public.revert_technical_import(uuid, integer) to authenticated;

revoke all on function app.can_import_technical(uuid), app.tech_text(jsonb, text, integer), app.tech_enum(jsonb, text, text[]),
  app.tech_date(jsonb, text), app.tech_number(jsonb, text, numeric, numeric, boolean), app.tech_validate_row(text, jsonb),
  app.tech_asset_modified(public.technical_assets), app.tech_diff(uuid, text, text, text),
  app.tech_insert_children(uuid, uuid, uuid, jsonb, uuid) from public, anon, authenticated;
-- Politiky RLS volají can_import_technical s právy dotazujícího.
grant execute on function app.can_import_technical(uuid) to authenticated;
