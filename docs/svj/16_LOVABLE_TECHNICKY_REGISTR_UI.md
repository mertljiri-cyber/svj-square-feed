# [SVJSQ] Zadání pro Lovable: technický registr nad databází (TEC-02/03)

Stav: **PŘIPRAVENO PRO LOVABLE**. Backend je v migracích `20261202100000_e2_technical_import.sql` a `20261203100000_e2_technical_assessments.sql`, ověřený testy `supabase/tests/technical-import.test.ts` a `technical-assessments.test.ts`. UI je zatím na statickém `src/data/technical-register.json` a localStorage.

## Prompt ke zkopírování

> Aplikuj migrace `supabase/migrations/20261202100000_e2_technical_import.sql` a `supabase/migrations/20261203100000_e2_technical_assessments.sql` a vygeneruj typy Supabase. Pak převeď technický registr ze statického JSON a localStorage na databázi:
>
> 1. **Technický přehled** (`src/pages/TechnicalRegister.tsx`): data z RPC `technical_register(p_organization_id)`. Stav zobrazuj podle `display.state`: `confirmed` = „A–E · ověřeno“ (s datem `physically_verified_on`), `unverified` = „A–E · neověřeno“, `unknown` = „Nezjištěno“ (žlutě, ne zeleně), `missing` = „Hodnocení chybí“ (šedě). Přidej filtr „chybí údaje v plánu ověření“ (`followups_missing_data > 0`) a „bez plánu ověření“ (`has_verification_plan = false`). Pokud registr v DB ještě neobsahuje žádné prvky, zobraz „Registr zatím nebyl importován“, ne prázdný seznam bez vysvětlení.
> 2. **Karta prvku** (`src/pages/TechnicalAssetDetail.tsx`, cesta podle `external_id`): data z RPC `technical_asset_card(p_asset_id)`. Zobraz aktuální stav, historii hodnocení (`assessments`, včetně nahrazených), důkazy (odkaz na dokument v archivu), zásahy, akce oprav a kroky plánu ověření. U kroku vypiš `missing` česky (`verification_method` = způsob ověření, `responsible` = odpovědná osoba, `due_on` = termín) a `overdue` jako „po termínu“.
> 3. **Plán ověření**: formulář volá `save_asset_followup(p_asset_id, p_followup_id, p_verification_method, p_next_step, p_responsible_text, p_due_on, p_technical_priority, p_technical_status, p_note, p_expected_row_version)`. Neúplný krok jde uložit; chyba PT409 = „Mezitím změnil někdo jiný, načtěte znovu“. Formulář ukaž jen při `can_propose = true`. localStorage odstraň.
> 4. **Návrh hodnocení**: při `can_propose` tlačítko „Navrhnout hodnocení“ → `propose_assessment(...)`, úprava návrhu `update_assessment_draft(...)`, připojení důkazu z archivu `attach_assessment_evidence(p_assessment_id, p_version_id)` (výběr z dokumentů, které uživatel vidí).
> 5. **Potvrzení**: tlačítko „Potvrdit hodnocení“ jen při `can_confirm = true` → `confirm_assessment(p_assessment_id, p_expected_row_version)`. Chyby PT422 zobraz srozumitelně (chybí datum fyzického ověření / důkaz / stav A–E). Vlastník tlačítka nevidí.
> 6. **Import Excelu** (stránka pro výbor, např. `/sprava/technicky-import`): soubor přečti v prohlížeči knihovnou `exceljs` do mřížky buněk (uložené hodnoty, bez vzorců), zavolej `dryRunImport` z `src/features/technical-import/dryRun.ts`, zobraz souhrn a nálezy (list, řádek, sloupec). Spočítej SHA-256 souboru (`crypto.subtle.digest`). Pak `stage_technical_import(p_organization_id, p_source_sha256, 'tec-excel-v1', p_file_name, toStagePayload(result))`, ukaž diff (create/update/unchanged/conflict) se zaškrtávátky a potvrď `commit_technical_import(batch_id, selected_ids, row_version)`. Konfliktní řádky nejdou zaškrtnout. Nic neimportuj automaticky.
>
> Neměň SQL migrace ani soubory v `src/features/technical-import` kromě nového adaptéru XLSX. Textace česky, bez slibu odborného posudku.

## Kontrola po Lovable

- Vlastník vidí registr a potvrzené/importované hodnocení, nevidí návrhy ani tlačítka pro úpravy.
- Technik s `technical:write` navrhne hodnocení a plán, ale nepotvrdí. Výbor nebo `technical:approve` potvrdí jen s datem a důkazem.
- Delegace se uděluje v Členech přes `grant_scope(membership, 'technical', 'write' | 'approve')`.
