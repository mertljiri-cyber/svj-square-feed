// TEC-01: suchý import technického Excelu. Čistá funkce bez I/O a bez zápisu do domény:
// vstupem je již přečtená mřížka buněk (uložené hodnoty, žádné vyhodnocování vzorců),
// výstupem je protokol, souhrn a diff create/update/unchanged/conflict/reserved/error.
// Spec: docs/svj/09_IMPORT_TECHNICKEHO_EXCELU.md, akceptace TEC-01 v docs/plan.md.

import {
  CONTEXT_SHEETS, FIRST_DATA_ROW, HEADER_ROW, PLAN_COLUMNS, PLAN_SHEET, REGISTER_COLUMNS, REGISTER_SHEET,
  VOCABULARIES, dashAlias, type ColumnSpec, type FieldKind, type PlanField, type RegisterField,
} from "./dictionaries";

export type CellValue = string | number | boolean | Date | null | undefined;
/** rows[0] je řádek 1 listu, rows[r][0] je sloupec A. */
export interface Sheet { name: string; rows: CellValue[][] }
export interface Workbook { sheets: Sheet[] }

export type Severity = "error" | "warning";
export interface Finding { severity: Severity; sheet: string; row?: number; column?: string; code: string; message: string }

export type Value = string | number | null;
export interface ParsedRow<F extends string> { row: number; values: Record<F, Value>; raw: Record<string, CellValue>; hash: string }

/** Prvek již převzatý dříve (pro diff). modifiedSinceImport = ruční změna po posledním importu (row_version). */
export interface ExistingAsset { externalId: string; sourceRowHash: string; modifiedSinceImport: boolean }

export type DiffKind = "create" | "update" | "unchanged" | "conflict";
export interface DiffEntry { externalId: string; row: number; kind: DiffKind; changedFields?: string[] }

export interface DryRunResult {
  writes: 0; // suchý import nikdy nezapisuje
  canCommit: boolean;
  findings: Finding[];
  assets: ParsedRow<RegisterField>[];
  reserved: { externalId: string; row: number; hash: string }[];
  repairActions: ParsedRow<PlanField>[];
  diff: DiffEntry[];
  summary: {
    identifiers: number; namedAssets: number; reserved: number; duplicateIds: number;
    explicitUnknownCondition: number; missingCondition: number; repairActions: number;
    filledEstimates: number; errors: number; warnings: number;
  };
}

const colIndex = (column: string) => column.charCodeAt(0) - 65;

function norm(value: CellValue): CellValue {
  if (typeof value === "string") {
    const s = value.normalize("NFC").trim();
    return s === "" ? null : s;
  }
  return value ?? null;
}

const isEmpty = (v: CellValue) => norm(v) === null;

// Excel 1900 datum: sériové číslo 25569 = 1970-01-01 (zahrnuje historickou chybu 29. 2. 1900).
function excelSerialToIso(serial: number): string | null {
  if (!Number.isFinite(serial) || serial < 1 || serial > 2958465) return null;
  const ms = Math.round((Math.floor(serial) - 25569) * 86400000);
  return new Date(ms).toISOString().slice(0, 10);
}

function isoDate(y: number, m: number, d: number): string | null {
  const dt = new Date(Date.UTC(y, m - 1, d));
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== m - 1 || dt.getUTCDate() !== d) return null;
  return dt.toISOString().slice(0, 10);
}

// Plochý tvar: projekt nemá strict, takže zúžení přes `ok` u sjednocení nefunguje.
type Conv = { ok: boolean; value?: Value; aliased?: boolean; message?: string };

function convert(kind: FieldKind, cell: CellValue): Conv {
  const v = norm(cell);
  if (v === null) return { ok: true, value: null };
  if (typeof v === "boolean") return { ok: false, message: "Neočekávaná logická hodnota." };
  switch (kind) {
    case "text":
      return { ok: true, value: v instanceof Date ? v.toISOString().slice(0, 10) : String(v) };
    case "date": {
      if (v instanceof Date) return Number.isNaN(v.getTime()) ? { ok: false, message: "Neplatné datum." } : { ok: true, value: v.toISOString().slice(0, 10) };
      if (typeof v === "number") {
        const iso = excelSerialToIso(v);
        return iso ? { ok: true, value: iso } : { ok: false, message: `Číslo ${v} není platné datum Excelu.` };
      }
      // Jednoznačné textové tvary: ISO RRRR-MM-DD a český D. M. RRRR. Jiné → karanténa.
      let m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(v);
      if (m) { const iso = isoDate(+m[1], +m[2], +m[3]); if (iso) return { ok: true, value: iso }; }
      m = /^(\d{1,2})\.\s?(\d{1,2})\.\s?(\d{4})$/.exec(v);
      if (m) { const iso = isoDate(+m[3], +m[2], +m[1]); if (iso) return { ok: true, value: iso }; }
      return { ok: false, message: `Nejednoznačné nebo neplatné datum „${v}“ – do karantény k ručnímu řešení.` };
    }
    case "year": {
      const n = typeof v === "number" ? v : /^\d{4}$/.test(String(v)) ? Number(v) : NaN;
      return Number.isInteger(n) && n >= 1800 && n <= 2200 ? { ok: true, value: n } : { ok: false, message: `„${String(v)}“ není rok.` };
    }
    case "money": {
      const n = typeof v === "number" ? v : Number(String(v).replace(/\s/g, "").replace(",", "."));
      if (!Number.isFinite(n)) return { ok: false, message: `„${String(v)}“ není částka.` };
      if (n < 0) return { ok: false, message: "Záporný odhad nákladů je k prověření." };
      return { ok: true, value: n };
    }
    default: {
      const vocab = VOCABULARIES[kind.slice("vocab:".length)];
      const s = String(v);
      if (s in vocab) return { ok: true, value: vocab[s] };
      const alias = dashAlias(s);
      if (alias !== s && alias in vocab) return { ok: true, value: vocab[alias], aliased: true };
      return { ok: false, message: `Neznámá hodnota „${s}“ (povoleno: ${Object.keys(vocab).join(", ")}).` };
    }
  }
}

function stableHash(raw: Record<string, CellValue>): string {
  // Deterministický klíč řádku (FNV-1a 32 b nad kanonickým JSON). Slouží k detekci změny, ne k bezpečnosti;
  // SHA-256 celého souboru počítá server při uložení zdroje.
  const text = JSON.stringify(Object.keys(raw).sort().map((k) => [k, raw[k] instanceof Date ? (raw[k] as Date).toISOString() : raw[k] ?? null]));
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) { h ^= text.charCodeAt(i); h = Math.imul(h, 0x01000193); }
  return (h >>> 0).toString(16).padStart(8, "0");
}

function checkHeaders<F extends string>(sheet: Sheet, cols: ColumnSpec<F>[], findings: Finding[]): boolean {
  const header = sheet.rows[HEADER_ROW - 1] ?? [];
  let ok = true;
  for (const c of cols) {
    const got = norm(header[colIndex(c.column)]);
    if (got !== c.header) {
      ok = false;
      findings.push({ severity: "error", sheet: sheet.name, row: HEADER_ROW, column: c.column, code: "header_mismatch",
        message: `Očekávaná hlavička „${c.header}“, nalezeno „${got ?? "(prázdné)"}“. Neznámá varianta vyžaduje nové mapování.` });
    }
  }
  const extra = header.slice(cols.length).findIndex((v) => !isEmpty(v));
  if (extra >= 0) {
    ok = false;
    findings.push({ severity: "error", sheet: sheet.name, row: HEADER_ROW, column: String.fromCharCode(65 + cols.length + extra),
      code: "header_unexpected", message: "Nečekaný sloupec za posledním mapovaným sloupcem." });
  }
  return ok;
}

function parseRows<F extends string>(sheet: Sheet, cols: ColumnSpec<F>[], findings: Finding[]): ParsedRow<F>[] {
  const out: ParsedRow<F>[] = [];
  // Čte se podle obsahu, ne podle formátovaného rozsahu: zcela prázdné řádky se ignorují.
  for (let r = FIRST_DATA_ROW - 1; r < sheet.rows.length; r++) {
    const cells = sheet.rows[r] ?? [];
    if (cols.every((c) => isEmpty(cells[colIndex(c.column)]))) continue;
    const row = r + 1;
    const raw: Record<string, CellValue> = {};
    const values = {} as Record<F, Value>;
    for (const c of cols) {
      const cell = cells[colIndex(c.column)];
      raw[c.column] = cell ?? null;
      const conv = convert(c.kind, cell);
      if (conv.ok) {
        values[c.field] = conv.value ?? null;
        if (conv.aliased) findings.push({ severity: "warning", sheet: sheet.name, row, column: c.column, code: "dash_alias",
          message: `Hodnota „${String(norm(cell))}“ převedena podle alias tabulky pomlček.` });
      } else {
        values[c.field] = null;
        findings.push({ severity: "error", sheet: sheet.name, row, column: c.column, code: "invalid_value", message: conv.message });
      }
    }
    out.push({ row, values, raw, hash: stableHash(raw) });
  }
  return out;
}

export function dryRunImport(workbook: Workbook, existing: ExistingAsset[] = []): DryRunResult {
  const findings: Finding[] = [];
  const byName = new Map(workbook.sheets.map((s) => [s.name.normalize("NFC").trim(), s]));
  const register = byName.get(REGISTER_SHEET);
  const plan = byName.get(PLAN_SHEET);
  if (!register) findings.push({ severity: "error", sheet: REGISTER_SHEET, code: "sheet_missing", message: "Chybí list Technický registr." });
  if (!plan) findings.push({ severity: "error", sheet: PLAN_SHEET, code: "sheet_missing", message: "Chybí list Plán oprav." });
  for (const name of CONTEXT_SHEETS) if (!byName.has(name))
    findings.push({ severity: "warning", sheet: name, code: "context_missing", message: "Kontextový list chybí; neimportuje se, jen se uchovává." });
  for (const name of byName.keys()) if (name !== REGISTER_SHEET && name !== PLAN_SHEET && !(CONTEXT_SHEETS as readonly string[]).includes(name))
    findings.push({ severity: "warning", sheet: name, code: "sheet_unknown", message: "Neznámý list se neimportuje." });

  const registerOk = register ? checkHeaders(register, REGISTER_COLUMNS, findings) : false;
  const planOk = plan ? checkHeaders(plan, PLAN_COLUMNS, findings) : false;
  const registerRows = register && registerOk ? parseRows(register, REGISTER_COLUMNS, findings) : [];
  const planRows = plan && planOk ? parseRows(plan, PLAN_COLUMNS, findings) : [];

  const assets: ParsedRow<RegisterField>[] = [];
  const reserved: { externalId: string; row: number; hash: string }[] = [];
  const seen = new Map<string, number>();
  let duplicateIds = 0;
  for (const r of registerRows) {
    const id = r.values.external_id as string | null;
    if (!id) {
      findings.push({ severity: "error", sheet: REGISTER_SHEET, row: r.row, column: "A", code: "id_missing", message: "Řádek má obsah, ale chybí ID." });
      continue;
    }
    if (seen.has(id)) {
      duplicateIds++;
      findings.push({ severity: "error", sheet: REGISTER_SHEET, row: r.row, column: "A", code: "id_duplicate",
        message: `Duplicitní ID ${id} (poprvé na řádku ${seen.get(id)}); „poslední vyhrává“ se nepoužije.` });
      continue;
    }
    seen.set(id, r.row);
    const onlyId = REGISTER_COLUMNS.slice(1).every((c) => isEmpty(r.raw[c.column]));
    if (onlyId) { reserved.push({ externalId: id, row: r.row, hash: r.hash }); continue; }
    if (!r.values.name) {
      findings.push({ severity: "error", sheet: REGISTER_SHEET, row: r.row, column: "C", code: "name_missing", message: `Prvek ${id} má data, ale chybí název.` });
      continue;
    }
    if (r.values.intervention_year !== null && r.values.intervention_summary === null)
      findings.push({ severity: "warning", sheet: REGISTER_SHEET, row: r.row, column: "N", code: "year_without_summary",
        message: "Rok zásahu bez popisu: událost se nezaloží bez kontroly." });
    assets.push(r);
  }

  const assetIds = new Set(assets.map((a) => a.values.external_id as string));
  const reservedIds = new Set(reserved.map((r) => r.externalId));
  const actionIds = new Map<string, number>();
  const repairActions: ParsedRow<PlanField>[] = [];
  for (const r of planRows) {
    const id = r.values.external_id as string | null;
    const ref = r.values.asset_external_id as string | null;
    const errs: Finding[] = [];
    if (!id) errs.push({ severity: "error", sheet: PLAN_SHEET, row: r.row, column: "A", code: "id_missing", message: "Akce nemá ID." });
    else if (actionIds.has(id)) errs.push({ severity: "error", sheet: PLAN_SHEET, row: r.row, column: "A", code: "id_duplicate", message: `Duplicitní ID akce ${id} (poprvé na řádku ${actionIds.get(id)}).` });
    if (!ref || !assetIds.has(ref)) errs.push({ severity: "error", sheet: PLAN_SHEET, row: r.row, column: "B", code: "asset_ref_invalid",
      message: ref && reservedIds.has(ref) ? `ID ${ref} je rezerva, ne aktivní prvek.` : `Odkaz na neexistující prvek „${ref ?? "(prázdné)"}“.` });
    if (!r.values.title) errs.push({ severity: "error", sheet: PLAN_SHEET, row: r.row, column: "C", code: "title_missing", message: "Akce nemá název." });
    if (id && !actionIds.has(id)) actionIds.set(id, r.row);
    findings.push(...errs);
    if (errs.length === 0) repairActions.push(r);
  }

  const existingById = new Map(existing.map((e) => [e.externalId, e]));
  const diff: DiffEntry[] = assets.map((a) => {
    const id = a.values.external_id as string;
    const prev = existingById.get(id);
    if (!prev) return { externalId: id, row: a.row, kind: "create" };
    if (prev.sourceRowHash === a.hash) return { externalId: id, row: a.row, kind: "unchanged" };
    return { externalId: id, row: a.row, kind: prev.modifiedSinceImport ? "conflict" : "update" };
  });
  // Chybějící řádek v novém souboru historický prvek nemaže – jen se ohlásí.
  for (const e of existing) if (!assetIds.has(e.externalId) && !reservedIds.has(e.externalId))
    findings.push({ severity: "warning", sheet: REGISTER_SHEET, code: "asset_absent", message: `Prvek ${e.externalId} ve zdroji chybí; nemaže se.` });

  const errors = findings.filter((f) => f.severity === "error").length;
  return {
    writes: 0,
    canCommit: errors === 0,
    findings, assets, reserved, repairActions, diff,
    summary: {
      identifiers: seen.size + duplicateIds,
      namedAssets: assets.length,
      reserved: reserved.length,
      duplicateIds,
      explicitUnknownCondition: assets.filter((a) => a.values.condition === "unknown").length,
      missingCondition: assets.filter((a) => a.values.condition === null).length,
      repairActions: repairActions.length,
      filledEstimates: assets.filter((a) => a.values.estimated_cost !== null).length + repairActions.filter((a) => a.values.estimated_cost !== null).length,
      errors,
      warnings: findings.length - errors,
    },
  };
}
