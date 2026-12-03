-- E2 / TEC-03: karta prvku, hodnocení a plán ověření.
-- Akceptace (docs/plan.md, TEC-03):
--  * Nezjištěno, chybějící hodnocení a A–E jsou rozlišeny; potvrzení A–E bez data a důkazu se odmítne.
--  * Rozpracovaný plán ověření lze uložit, chybějící metoda/odpovědnost/termín zůstává viditelný;
--    potvrzení hodnocení vytváří novou historickou verzi (předchozí zůstane jako superseded).
--  * Obyčejný vlastník ani AI nemohou potvrdit stav; technik bez approve grantu jej pouze navrhne.
-- Navazuje na 20261202100000_e2_technical_import.sql a archiv (E1, document_versions).

-- ---------------------------------------------------------------------------
-- Schéma
-- ---------------------------------------------------------------------------

alter table public.technical_assessments
  add column confirmed_by uuid references auth.users (id) on delete set null,
  add column confirmed_at timestamptz,
  add column updated_at timestamptz not null default now(),
  add column row_version integer not null default 1,
  add constraint technical_assessments_confirm_check check (
    approval_state <> 'confirmed'
    or (confirmed_by is not null and confirmed_at is not null and physically_verified_on is not null
        and condition in ('A', 'B', 'C', 'D', 'E'))
  ),
  add constraint technical_assessments_org_id_unique unique (organization_id, id);

alter table public.asset_followups
  add column verification_method text check (verification_method is null or length(verification_method) <= 500),
  add column note text check (note is null or length(note) <= 2000),
  add column created_by uuid references auth.users (id) on delete set null,
  add column updated_at timestamptz not null default now(),
  add column row_version integer not null default 1;

create table public.assessment_evidence (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  assessment_id uuid not null,
  document_id uuid not null,
  version_id uuid not null,
  added_by uuid references auth.users (id) on delete set null,
  added_at timestamptz not null default now(),
  unique (assessment_id, version_id),
  foreign key (organization_id, assessment_id) references public.technical_assessments (organization_id, id) on delete cascade,
  foreign key (document_id, version_id) references public.document_versions (document_id, id)
);

-- ---------------------------------------------------------------------------
-- Triggery: potvrzené hodnocení je neměnné, kromě přechodu na superseded
-- ---------------------------------------------------------------------------

create or replace function app.assessment_immutable_guard()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if old.approval_state in ('confirmed', 'superseded') and old.confirmed_at is not null then
      raise exception 'Potvrzené hodnocení nelze smazat.' using errcode = 'PT403';
    end if;
    return old;
  end if;
  if old.approval_state = 'superseded' then
    raise exception 'Nahrazené hodnocení je historický záznam a nelze jej měnit.' using errcode = 'PT403';
  end if;
  if old.approval_state = 'confirmed' then
    if new.approval_state <> 'superseded'
       or (to_jsonb(new) - array['approval_state', 'updated_at', 'row_version'])
          is distinct from (to_jsonb(old) - array['approval_state', 'updated_at', 'row_version']) then
      raise exception 'Potvrzené hodnocení je neměnné; změna vyžaduje nové hodnocení.' using errcode = 'PT403';
    end if;
  end if;
  return new;
end $$;

create trigger technical_assessments_immutable before update or delete on public.technical_assessments
  for each row execute function app.assessment_immutable_guard();
create trigger technical_assessments_updated_at before update on public.technical_assessments
  for each row execute function app.set_updated_at();
create trigger technical_assessments_row_version before update on public.technical_assessments
  for each row execute function app.bump_row_version();
create trigger technical_assessments_protect before update on public.technical_assessments
  for each row execute function app.protect_columns('id', 'organization_id', 'asset_id', 'source_import_id', 'created_by', 'created_at');

create trigger asset_followups_updated_at before update on public.asset_followups
  for each row execute function app.set_updated_at();
create trigger asset_followups_row_version before update on public.asset_followups
  for each row execute function app.bump_row_version();
create trigger asset_followups_protect before update on public.asset_followups
  for each row execute function app.protect_columns('id', 'organization_id', 'asset_id', 'source_import_id', 'created_at');
create trigger asset_followups_audit after insert or update or delete on public.asset_followups
  for each row execute function app.audit_row('note');

create trigger assessment_evidence_no_update before update or delete on public.assessment_evidence
  for each row execute function app.audit_append_only();

-- ---------------------------------------------------------------------------
-- Oprávnění
-- ---------------------------------------------------------------------------

-- Navrhovat hodnocení a plánovat ověření: výbor nebo delegace technical:write.
create or replace function app.can_manage_technical(p_org uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.can_manage(p_org, 'technical');
$$;

-- Potvrdit hodnocení: výbor nebo výslovná delegace technical:approve.
create or replace function app.can_approve_technical(p_org uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.can_approve(p_org, 'technical');
$$;

-- Rozpracované návrhy vidí jen ti, kdo technický registr spravují; vlastník vidí importované,
-- potvrzené a nahrazené (historie) hodnocení.
drop policy technical_assessments_member_read on public.technical_assessments;
create policy technical_assessments_member_read on public.technical_assessments for select to authenticated
  using (app.is_active_member(organization_id) and approval_state <> 'draft');
create policy technical_assessments_manager_read on public.technical_assessments for select to authenticated
  using (app.can_manage_technical(organization_id));

alter table public.assessment_evidence enable row level security;
revoke all on public.assessment_evidence from anon, authenticated;
grant select on public.assessment_evidence to authenticated;
-- Důkaz vidí jen ten, kdo smí číst hodnocení i samotný dokument (vazba nerozšiřuje přístup k archivu).
create policy assessment_evidence_read on public.assessment_evidence for select to authenticated
  using (
    app.can_read_document(document_id)
    and exists (select 1 from public.technical_assessments a where a.id = assessment_evidence.assessment_id
                and (app.can_manage_technical(a.organization_id)
                     or (a.approval_state <> 'draft' and app.is_active_member(a.organization_id))))
  );

-- ---------------------------------------------------------------------------
-- RPC: hodnocení
-- ---------------------------------------------------------------------------

create or replace function public.propose_assessment(
  p_asset_id uuid, p_condition text, p_description text, p_source_text text, p_source_date date,
  p_physically_verified_on date, p_verifier_text text, p_knowledge_confidence text
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := app.require_user();
  v_asset public.technical_assets%rowtype;
  v_vals jsonb;
  v_n jsonb;
  v_id uuid;
begin
  select * into v_asset from public.technical_assets where id = p_asset_id;
  if v_asset.id is null or not app.is_active_member(v_asset.organization_id) then
    raise exception 'Prvek nebyl nalezen.' using errcode = 'PT404';
  end if;
  if not app.can_manage_technical(v_asset.organization_id) then
    raise exception 'Hodnocení navrhuje výbor nebo pověřený technik.' using errcode = 'PT403';
  end if;
  if p_physically_verified_on > current_date or p_source_date > current_date then
    raise exception 'Datum ověření ani zdroje nesmí být v budoucnosti.' using errcode = 'PT422';
  end if;
  v_vals := jsonb_build_object('name', 'x', 'condition', p_condition, 'description', p_description,
    'source_text', p_source_text, 'verifier_text', p_verifier_text, 'knowledge_confidence', p_knowledge_confidence);
  v_n := app.tech_validate_row('asset', v_vals);
  perform app.enforce_rate_limit('propose_assessment', 100, interval '1 hour');
  insert into public.technical_assessments (organization_id, asset_id, condition, description, source_text, source_date,
    physically_verified_on, verifier_text, knowledge_confidence, approval_state, created_by)
  values (v_asset.organization_id, v_asset.id, v_n ->> 'condition', v_n ->> 'description', v_n ->> 'source_text', p_source_date,
    p_physically_verified_on, v_n ->> 'verifier_text', v_n ->> 'knowledge_confidence', 'draft', v_uid)
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.update_assessment_draft(
  p_assessment_id uuid, p_condition text, p_description text, p_source_text text, p_source_date date,
  p_physically_verified_on date, p_verifier_text text, p_knowledge_confidence text, p_expected_row_version integer
) returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_a public.technical_assessments%rowtype;
  v_n jsonb;
  v_version integer;
begin
  perform app.require_user();
  select * into v_a from public.technical_assessments where id = p_assessment_id for update;
  if v_a.id is null or not app.can_manage_technical(v_a.organization_id) then
    raise exception 'Hodnocení nebylo nalezeno.' using errcode = 'PT404';
  end if;
  if v_a.approval_state <> 'draft' then
    raise exception 'Upravit lze jen rozpracovaný návrh.' using errcode = 'PT409';
  end if;
  if p_expected_row_version is distinct from v_a.row_version then
    raise exception 'Návrh byl mezitím změněn.' using errcode = 'PT409';
  end if;
  if p_physically_verified_on > current_date or p_source_date > current_date then
    raise exception 'Datum ověření ani zdroje nesmí být v budoucnosti.' using errcode = 'PT422';
  end if;
  v_n := app.tech_validate_row('asset', jsonb_build_object('name', 'x', 'condition', p_condition, 'description', p_description,
    'source_text', p_source_text, 'verifier_text', p_verifier_text, 'knowledge_confidence', p_knowledge_confidence));
  update public.technical_assessments set condition = v_n ->> 'condition', description = v_n ->> 'description',
    source_text = v_n ->> 'source_text', source_date = p_source_date, physically_verified_on = p_physically_verified_on,
    verifier_text = v_n ->> 'verifier_text', knowledge_confidence = v_n ->> 'knowledge_confidence'
  where id = v_a.id returning row_version into v_version;
  return v_version;
end $$;

create or replace function public.attach_assessment_evidence(p_assessment_id uuid, p_version_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_a public.technical_assessments%rowtype;
  v public.document_versions%rowtype;
begin
  perform app.require_user();
  select * into v_a from public.technical_assessments where id = p_assessment_id for share;
  if v_a.id is null or not app.can_manage_technical(v_a.organization_id) then
    raise exception 'Hodnocení nebylo nalezeno.' using errcode = 'PT404';
  end if;
  if v_a.approval_state <> 'draft' then
    raise exception 'Důkaz lze připojit jen k rozpracovanému návrhu.' using errcode = 'PT409';
  end if;
  select dv.* into v from public.document_versions dv
    join public.documents d on d.id = dv.document_id
    where dv.id = p_version_id and dv.organization_id = v_a.organization_id
      and dv.upload_status = 'ready' and app.can_read_document(d.id)
    for share of d;
  if v.id is null then
    raise exception 'Verze dokumentu nebyla nalezena.' using errcode = 'PT404';
  end if;
  insert into public.assessment_evidence (organization_id, assessment_id, document_id, version_id, added_by)
  values (v_a.organization_id, v_a.id, v.document_id, v.id, auth.uid())
  on conflict (assessment_id, version_id) do nothing;
  if found then
    perform app.log_event(v_a.organization_id, 'attach_assessment_evidence', 'technical_assessments', v_a.id::text,
      jsonb_build_object('version_id', v.id));
  end if;
end $$;

-- Potvrzení: jen výbor / technical:approve, jen A–E, s datem fyzického ověření a aspoň jedním
-- čitelným důkazem. Předchozí platné hodnocení (importované i potvrzené) se nahradí a zůstane v historii.
create or replace function public.confirm_assessment(p_assessment_id uuid, p_expected_row_version integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := app.require_user();
  v_a public.technical_assessments%rowtype;
  v_superseded integer;
begin
  select * into v_a from public.technical_assessments where id = p_assessment_id for update;
  if v_a.id is null or not app.can_manage_technical(v_a.organization_id) and not app.can_approve_technical(v_a.organization_id) then
    raise exception 'Hodnocení nebylo nalezeno.' using errcode = 'PT404';
  end if;
  if not app.can_approve_technical(v_a.organization_id) then
    raise exception 'Potvrdit technický stav smí jen výbor nebo pověřený schvalovatel; technik jej jen navrhuje.' using errcode = 'PT403';
  end if;
  if v_a.approval_state <> 'draft' then
    raise exception 'Potvrdit lze jen rozpracovaný návrh.' using errcode = 'PT409';
  end if;
  if p_expected_row_version is distinct from v_a.row_version then
    raise exception 'Návrh byl mezitím změněn.' using errcode = 'PT409';
  end if;
  if v_a.condition is null or v_a.condition not in ('A', 'B', 'C', 'D', 'E') then
    raise exception 'Potvrdit lze jen hodnocení A–E; „Nezjištěno“ ani chybějící stav nejsou odborné hodnocení.' using errcode = 'PT422';
  end if;
  if v_a.physically_verified_on is null then
    raise exception 'Potvrzení vyžaduje datum fyzického ověření.' using errcode = 'PT422';
  end if;
  -- Důkaz musí být připravená verze dokumentu, kterou potvrzující sám smí číst.
  if not exists (
    select 1 from public.assessment_evidence e
    join public.document_versions dv on dv.id = e.version_id
    where e.assessment_id = v_a.id and dv.upload_status = 'ready' and app.can_read_document(e.document_id)
  ) then
    raise exception 'Potvrzení vyžaduje alespoň jeden doložený podklad z archivu.' using errcode = 'PT422';
  end if;

  perform pg_advisory_xact_lock(hashtext('technical_assessment:' || v_a.asset_id::text));
  update public.technical_assessments set approval_state = 'superseded'
  where asset_id = v_a.asset_id and id <> v_a.id and approval_state in ('imported', 'confirmed');
  get diagnostics v_superseded = row_count;
  update public.technical_assessments set approval_state = 'confirmed', confirmed_by = v_uid, confirmed_at = now()
  where id = v_a.id;
  perform app.log_event(v_a.organization_id, 'technical_assessment.confirmed', 'technical_assessments', v_a.id::text,
    jsonb_build_object('asset_id', v_a.asset_id, 'condition', v_a.condition, 'superseded', v_superseded));
  return jsonb_build_object('id', v_a.id, 'condition', v_a.condition, 'superseded', v_superseded);
end $$;

-- ---------------------------------------------------------------------------
-- RPC: plán ověření (asset_followups); neúplný krok lze uložit, nedostatky se vracejí
-- ---------------------------------------------------------------------------

create or replace function app.followup_missing(p_f public.asset_followups)
returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_agg(m order by m), '[]'::jsonb) from unnest(array[
    case when p_f.verification_method is null then 'verification_method' end,
    case when p_f.responsible_text is null then 'responsible' end,
    case when p_f.due_on is null then 'due_on' end
  ]) as m where m is not null;
$$;

create or replace function public.save_asset_followup(
  p_asset_id uuid, p_followup_id uuid, p_verification_method text, p_next_step text, p_responsible_text text,
  p_due_on date, p_technical_priority text, p_technical_status text, p_note text, p_expected_row_version integer
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := app.require_user();
  v_asset public.technical_assets%rowtype;
  v_f public.asset_followups%rowtype;
  v_n jsonb;
  v_method text := nullif(btrim(coalesce(p_verification_method, '')), '');
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  select * into v_asset from public.technical_assets where id = p_asset_id;
  if v_asset.id is null or not app.is_active_member(v_asset.organization_id) then
    raise exception 'Prvek nebyl nalezen.' using errcode = 'PT404';
  end if;
  if not app.can_manage_technical(v_asset.organization_id) then
    raise exception 'Plán ověření spravuje výbor nebo pověřený technik.' using errcode = 'PT403';
  end if;
  if v_method is not null and length(v_method) > 500 then
    raise exception 'Způsob ověření je delší než 500 znaků.' using errcode = 'PT422';
  end if;
  if v_note is not null and length(v_note) > 2000 then
    raise exception 'Poznámka je delší než 2000 znaků.' using errcode = 'PT422';
  end if;
  v_n := app.tech_validate_row('asset', jsonb_build_object('name', 'x', 'next_step', p_next_step,
    'responsible_text', p_responsible_text, 'technical_priority', p_technical_priority, 'technical_status', p_technical_status));

  if p_followup_id is null then
    perform app.enforce_rate_limit('save_asset_followup', 200, interval '1 hour');
    insert into public.asset_followups (organization_id, asset_id, verification_method, next_step, responsible_text, due_on,
      technical_priority, technical_status, note, created_by)
    values (v_asset.organization_id, v_asset.id, v_method, v_n ->> 'next_step', v_n ->> 'responsible_text', p_due_on,
      v_n ->> 'technical_priority', coalesce(v_n ->> 'technical_status', 'open'), v_note, v_uid)
    returning * into v_f;
  else
    select * into v_f from public.asset_followups where id = p_followup_id and asset_id = v_asset.id for update;
    if v_f.id is null then
      raise exception 'Krok plánu nebyl nalezen.' using errcode = 'PT404';
    end if;
    if p_expected_row_version is distinct from v_f.row_version then
      raise exception 'Krok plánu byl mezitím změněn.' using errcode = 'PT409';
    end if;
    update public.asset_followups set verification_method = v_method, next_step = v_n ->> 'next_step',
      responsible_text = v_n ->> 'responsible_text', due_on = p_due_on, technical_priority = v_n ->> 'technical_priority',
      technical_status = coalesce(v_n ->> 'technical_status', v_f.technical_status), note = v_note
    where id = v_f.id returning * into v_f;
  end if;
  return jsonb_build_object('id', v_f.id, 'row_version', v_f.row_version, 'missing', app.followup_missing(v_f),
    'overdue', v_f.due_on is not null and v_f.due_on < current_date and coalesce(v_f.technical_status, 'open') not in ('closed'));
end $$;

-- ---------------------------------------------------------------------------
-- RPC: karta prvku a přehled registru (čtení; rozlišuje unknown / missing / imported / confirmed)
-- ---------------------------------------------------------------------------

-- Zobrazovaný stav: potvrzené hodnocení má přednost; jinak importované (neověřené) hodnocení.
create or replace function app.asset_display_state(p_asset uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with cur as (
    select condition, approval_state, physically_verified_on, confirmed_at
    from public.technical_assessments
    where asset_id = p_asset and approval_state in ('confirmed', 'imported')
    order by (approval_state = 'confirmed') desc, created_at desc
    limit 1
  )
  select case
    when not exists (select 1 from cur) then jsonb_build_object('state', 'missing')
    else (select jsonb_build_object(
      'state', case when condition is null then 'missing' when condition = 'unknown' then 'unknown'
                    when approval_state = 'confirmed' then 'confirmed' else 'unverified' end,
      'condition', condition, 'approval_state', approval_state,
      'physically_verified_on', physically_verified_on, 'confirmed_at', confirmed_at) from cur)
  end;
$$;

create or replace function public.technical_register(p_organization_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.require_user();
  if not app.is_active_member(p_organization_id) then
    raise exception 'Registr je dostupný jen aktivním členům SVJ.' using errcode = 'PT403';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', a.id, 'external_id', a.external_id, 'area', a.area, 'name', a.name, 'location_text', a.location_text,
      'criticality', a.criticality, 'record_state', a.record_state,
      'display', app.asset_display_state(a.id),
      'open_followups', (select count(*) from public.asset_followups f where f.asset_id = a.id and coalesce(f.technical_status, 'open') <> 'closed'),
      'followups_missing_data', (select count(*) from public.asset_followups f where f.asset_id = a.id
        and coalesce(f.technical_status, 'open') <> 'closed' and jsonb_array_length(app.followup_missing(f)) > 0),
      'has_verification_plan', exists (select 1 from public.asset_followups f where f.asset_id = a.id and coalesce(f.technical_status, 'open') <> 'closed')
    ) order by a.external_id)
    from public.technical_assets a where a.organization_id = p_organization_id and a.record_state <> 'archived'
  ), '[]'::jsonb);
end $$;

create or replace function public.technical_asset_card(p_asset_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_a public.technical_assets%rowtype;
  v_manager boolean;
begin
  perform app.require_user();
  select * into v_a from public.technical_assets where id = p_asset_id;
  if v_a.id is null or not app.is_active_member(v_a.organization_id) then
    raise exception 'Prvek nebyl nalezen.' using errcode = 'PT404';
  end if;
  v_manager := app.can_manage_technical(v_a.organization_id);
  return jsonb_build_object(
    'asset', jsonb_build_object('id', v_a.id, 'external_id', v_a.external_id, 'area', v_a.area, 'name', v_a.name,
      'location_text', v_a.location_text, 'criticality', v_a.criticality, 'record_state', v_a.record_state, 'row_version', v_a.row_version),
    'display', app.asset_display_state(v_a.id),
    'can_propose', v_manager,
    'can_confirm', app.can_approve_technical(v_a.organization_id),
    'assessments', coalesce((
      select jsonb_agg(jsonb_build_object('id', s.id, 'condition', s.condition, 'approval_state', s.approval_state,
        'description', s.description, 'source_text', s.source_text, 'source_date', s.source_date,
        'physically_verified_on', s.physically_verified_on, 'verifier_text', s.verifier_text,
        'knowledge_confidence', s.knowledge_confidence, 'confirmed_at', s.confirmed_at, 'created_at', s.created_at,
        'row_version', s.row_version,
        'evidence', coalesce((select jsonb_agg(jsonb_build_object('document_id', e.document_id, 'version_id', e.version_id) order by e.added_at)
                              from public.assessment_evidence e
                              where e.assessment_id = s.id and app.can_read_document(e.document_id)), '[]'::jsonb))
        order by s.created_at desc)
      from public.technical_assessments s
      where s.asset_id = v_a.id and (s.approval_state <> 'draft' or v_manager)), '[]'::jsonb),
    'followups', coalesce((
      select jsonb_agg(jsonb_build_object('id', f.id, 'verification_method', f.verification_method, 'next_step', f.next_step,
        'responsible_text', f.responsible_text, 'due_on', f.due_on, 'technical_priority', f.technical_priority,
        'technical_status', f.technical_status, 'note', f.note, 'row_version', f.row_version,
        'missing', app.followup_missing(f),
        'overdue', f.due_on is not null and f.due_on < current_date and coalesce(f.technical_status, 'open') <> 'closed')
        order by f.created_at)
      from public.asset_followups f where f.asset_id = v_a.id), '[]'::jsonb),
    'maintenance_events', coalesce((
      select jsonb_agg(jsonb_build_object('summary', m.intervention_summary, 'year', m.intervention_year, 'performed_on', m.performed_on)
        order by m.intervention_year desc nulls last)
      from public.maintenance_events m where m.asset_id = v_a.id), '[]'::jsonb),
    'repair_actions', coalesce((
      select jsonb_agg(jsonb_build_object('id', r.id, 'external_id', r.external_id, 'title', r.title,
        'preparation_status', r.preparation_status, 'planned_year', r.planned_year) order by r.external_id)
      from public.repair_actions r where r.asset_id = v_a.id), '[]'::jsonb)
  );
end $$;

-- ---------------------------------------------------------------------------
-- Granty funkcí
-- ---------------------------------------------------------------------------

revoke all on function public.propose_assessment(uuid, text, text, text, date, date, text, text) from public, anon;
revoke all on function public.update_assessment_draft(uuid, text, text, text, date, date, text, text, integer) from public, anon;
revoke all on function public.attach_assessment_evidence(uuid, uuid) from public, anon;
revoke all on function public.confirm_assessment(uuid, integer) from public, anon;
revoke all on function public.save_asset_followup(uuid, uuid, text, text, text, date, text, text, text, integer) from public, anon;
revoke all on function public.technical_register(uuid) from public, anon;
revoke all on function public.technical_asset_card(uuid) from public, anon;
grant execute on function public.propose_assessment(uuid, text, text, text, date, date, text, text) to authenticated;
grant execute on function public.update_assessment_draft(uuid, text, text, text, date, date, text, text, integer) to authenticated;
grant execute on function public.attach_assessment_evidence(uuid, uuid) to authenticated;
grant execute on function public.confirm_assessment(uuid, integer) to authenticated;
grant execute on function public.save_asset_followup(uuid, uuid, text, text, text, date, text, text, text, integer) to authenticated;
grant execute on function public.technical_register(uuid) to authenticated;
grant execute on function public.technical_asset_card(uuid) to authenticated;

revoke all on function app.assessment_immutable_guard(), app.followup_missing(public.asset_followups),
  app.asset_display_state(uuid) from public, anon, authenticated;
revoke all on function app.can_manage_technical(uuid), app.can_approve_technical(uuid) from public, anon;
-- Politiky RLS volají tyto funkce s právy dotazujícího.
grant execute on function app.can_manage_technical(uuid), app.can_approve_technical(uuid) to authenticated;
