// TEC-02: převod výsledku suchého importu na vstup RPC public.stage_technical_import.
// Server řádky znovu validuje (supabase/migrations/20261202100000_e2_technical_import.sql).

import type { CellValue, DryRunResult, ParsedRow } from "./dryRun";

export const MAPPING_VERSION = "tec-excel-v1";

export interface StageRow {
  sheet: "register" | "plan";
  row: number;
  kind: "asset" | "reserved" | "repair_action";
  external_id: string;
  row_hash: string;
  raw: Record<string, string | number | boolean | null>;
  values: Record<string, string | number | null>;
}

const rawJson = (raw: Record<string, CellValue>) =>
  Object.fromEntries(Object.entries(raw).map(([k, v]) => [k, v instanceof Date ? v.toISOString() : v ?? null]));

function fields<F extends string>(row: ParsedRow<F>, skip: string[]): Record<string, string | number | null> {
  return Object.fromEntries(Object.entries(row.values).filter(([k]) => !skip.includes(k))) as Record<string, string | number | null>;
}

/** Odmítne výsledek s chybami: chyby se nesmějí tiše přeskočit. */
export function toStagePayload(result: DryRunResult): StageRow[] {
  if (!result.canCommit) throw new Error("Suchý import obsahuje chyby; nejprve je vyřešte.");
  const rows: StageRow[] = [];
  for (const a of result.assets) {
    rows.push({ sheet: "register", row: a.row, kind: "asset", external_id: String(a.values.external_id), row_hash: a.hash,
      raw: rawJson(a.raw), values: fields(a, ["external_id"]) });
  }
  for (const r of result.reserved) {
    rows.push({ sheet: "register", row: r.row, kind: "reserved", external_id: r.externalId,
      row_hash: r.hash,
      raw: { A: r.externalId }, values: {} });
  }
  for (const a of result.repairActions) {
    rows.push({ sheet: "plan", row: a.row, kind: "repair_action", external_id: String(a.values.external_id), row_hash: a.hash,
      raw: rawJson(a.raw), values: fields(a, ["external_id"]) });
  }
  return rows.sort((x, y) => (x.sheet === y.sheet ? x.row - y.row : x.sheet === "register" ? -1 : 1));
}
