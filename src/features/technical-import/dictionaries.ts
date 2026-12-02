// TEC-01: slovníky a hlavičky podle docs/svj/09_IMPORT_TECHNICKEHO_EXCELU.md (oddíly 3–5).
// Hlavičky jsou převzaté ze specifikace; proti skutečnému sešitu je nutné je ověřit
// (neznámá varianta hlavičky je chyba struktury, ne tiché přemapování).

export const REGISTER_SHEET = "Technický registr";
export const PLAN_SHEET = "Plán oprav";
export const CONTEXT_SHEETS = ["Závazný rámec", "Přehled", "Číselník"] as const;
export const HEADER_ROW = 3;
export const FIRST_DATA_ROW = 4;

export type RegisterField =
  | "external_id" | "area" | "name" | "location_text" | "criticality"
  | "condition" | "description" | "source_text" | "source_date" | "physically_verified_on"
  | "verifier_text" | "knowledge_confidence" | "intervention_summary" | "intervention_year"
  | "next_step" | "technical_priority" | "intervention_horizon" | "estimated_cost"
  | "estimate_confidence" | "responsible_text" | "due_on" | "technical_status" | "source_updated_on";

export type FieldKind = "text" | "date" | "year" | "money" | `vocab:${string}`;

export interface ColumnSpec<F extends string> { column: string; header: string; field: F; kind: FieldKind }

export const REGISTER_COLUMNS: ColumnSpec<RegisterField>[] = [
  { column: "A", header: "ID", field: "external_id", kind: "text" },
  { column: "B", header: "Oblast", field: "area", kind: "text" },
  { column: "C", header: "Prvek / systém", field: "name", kind: "text" },
  { column: "D", header: "Umístění / rozsah", field: "location_text", kind: "text" },
  { column: "E", header: "Kritičnost", field: "criticality", kind: "vocab:criticality" },
  { column: "F", header: "Stav", field: "condition", kind: "vocab:condition" },
  { column: "G", header: "Popis stavu / závady", field: "description", kind: "text" },
  { column: "H", header: "Zdroj informace", field: "source_text", kind: "text" },
  { column: "I", header: "Datum zdroje", field: "source_date", kind: "date" },
  { column: "J", header: "Poslední fyzické ověření", field: "physically_verified_on", kind: "date" },
  { column: "K", header: "Ověřil / autor", field: "verifier_text", kind: "text" },
  { column: "L", header: "Jistota znalosti", field: "knowledge_confidence", kind: "vocab:knowledge" },
  { column: "M", header: "Poslední významný zásah", field: "intervention_summary", kind: "text" },
  { column: "N", header: "Rok zásahu", field: "intervention_year", kind: "year" },
  { column: "O", header: "Doporučený další krok", field: "next_step", kind: "text" },
  { column: "P", header: "Priorita", field: "technical_priority", kind: "vocab:register_priority" },
  { column: "Q", header: "Horizont zásahu", field: "intervention_horizon", kind: "vocab:horizon" },
  { column: "R", header: "Odhad nákladů Kč", field: "estimated_cost", kind: "money" },
  { column: "S", header: "Jistota odhadu", field: "estimate_confidence", kind: "vocab:estimate" },
  { column: "T", header: "Odpovědnost", field: "responsible_text", kind: "text" },
  { column: "U", header: "Termín dalšího kroku", field: "due_on", kind: "date" },
  { column: "V", header: "Status", field: "technical_status", kind: "vocab:register_status" },
  { column: "W", header: "Poslední aktualizace", field: "source_updated_on", kind: "date" },
];

export type PlanField =
  | "external_id" | "asset_external_id" | "title" | "reason" | "technical_priority" | "planned_year"
  | "estimated_cost" | "estimate_confidence" | "preparation_status" | "decision_text"
  | "responsible_text" | "next_milestone" | "milestone_due_on" | "note";

export const PLAN_COLUMNS: ColumnSpec<PlanField>[] = [
  { column: "A", header: "ID akce", field: "external_id", kind: "text" },
  { column: "B", header: "ID prvku", field: "asset_external_id", kind: "text" },
  { column: "C", header: "Název akce", field: "title", kind: "text" },
  { column: "D", header: "Důvod / vazba na stav", field: "reason", kind: "text" },
  { column: "E", header: "Priorita", field: "technical_priority", kind: "vocab:plan_priority" },
  { column: "F", header: "Plánovaný rok", field: "planned_year", kind: "year" },
  { column: "G", header: "Odhad nákladů Kč", field: "estimated_cost", kind: "money" },
  { column: "H", header: "Jistota odhadu", field: "estimate_confidence", kind: "vocab:estimate" },
  { column: "I", header: "Stav přípravy", field: "preparation_status", kind: "vocab:preparation" },
  { column: "J", header: "Rozhodnutí shromáždění", field: "decision_text", kind: "text" },
  { column: "K", header: "Odpovědnost", field: "responsible_text", kind: "text" },
  { column: "L", header: "Další milník", field: "next_milestone", kind: "text" },
  { column: "M", header: "Termín milníku", field: "milestone_due_on", kind: "date" },
  { column: "N", header: "Poznámka", field: "note", kind: "text" },
];

const priorities = {
  "P1 – ihned": "P1", "P2 – do 1 roku": "P2", "P3 – 1–3 roky": "P3", "P4 – 3–5 let": "P4", "P5 – >5 let": "P5",
};

// Hodnoty listu Číselník a seznamových validací. Klíč = zdrojový text (NFC, oříznutý).
export const VOCABULARIES: Record<string, Record<string, string>> = {
  criticality: { "Vysoká": "high", "Střední": "medium", "Nízká": "low" },
  condition: {
    "A – velmi dobrý": "A", "B – dobrý": "B", "C – uspokojivý": "C", "D – špatný": "D", "E – kritický": "E",
    "Nezjištěno": "unknown",
  },
  knowledge: { "Vysoká": "high", "Střední": "medium", "Nízká": "low", "Nezjištěno": "unknown" },
  register_priority: { ...priorities, "Sledovat": "monitor" },
  // Plán oprav podle validace „Sledovat“ nepovoluje.
  plan_priority: { ...priorities },
  horizon: {
    "0–1 rok": "h0_1", "1–3 roky": "h1_3", "3–5 let": "h3_5", "5–10 let": "h5_10", ">10 let": "h10_plus",
    "Bez zásahu": "no_intervention", "Neurčeno": "undetermined",
  },
  estimate: { "Vysoká": "high", "Střední": "medium", "Nízká": "low", "Nezpracován": "not_prepared" },
  register_status: {
    "Otevřeno": "open", "Plánováno": "planned", "Objednáno": "ordered", "Realizace": "in_progress",
    "Uzavřeno": "closed", "Sledovat": "monitor",
  },
  preparation: {
    "Námět": "idea", "Prověřit": "investigate", "Projekt / nabídky": "design_quotes", "Ke schválení": "for_approval",
    "Schváleno": "approved", "Objednáno": "ordered", "Realizace": "in_progress", "Dokončeno": "completed",
  },
};

/** Explicitní alias tabulka: jiný typ pomlčky v jinak shodné hodnotě. Použití se hlásí jako varování. */
export function dashAlias(value: string): string {
  return value.replace(/\s[-—‒]\s/g, " – ").replace(/(\d)[-—‒](\d)/g, "$1–$2");
}
