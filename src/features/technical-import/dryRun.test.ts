import { describe, expect, it } from "vitest";
import { PLAN_COLUMNS, REGISTER_COLUMNS } from "./dictionaries";
import { dryRunImport, type CellValue, type Sheet, type Workbook } from "./dryRun";

// Syntetický sešit se stejnou strukturou jako referenční zdroj (21 pojmenovaných prvků, 4 rezervy,
// prázdný Plán oprav, formátované prázdné řádky). Neobsahuje skutečná data SVJ.
const blank = (n: number): CellValue[] => Array.from({ length: n }, () => null);

function registerSheet(dataRows: CellValue[][]): Sheet {
  const rows: CellValue[][] = [["Syntetický registr"], [], REGISTER_COLUMNS.map((c) => c.header), ...dataRows];
  while (rows.length < 196) rows.push(blank(23)); // formátovaný rozsah do W196
  return { name: "Technický registr", rows };
}

function planSheet(dataRows: CellValue[][] = []): Sheet {
  const rows: CellValue[][] = [["Plán oprav"], [], PLAN_COLUMNS.map((c) => c.header), ...dataRows];
  while (rows.length < 200) rows.push(blank(14));
  return { name: "Plán oprav", rows };
}

const id = (n: number) => `T-${String(n).padStart(3, "0")}`;
function named(n: number, overrides: Record<string, CellValue> = {}): CellValue[] {
  const row = blank(23);
  row[0] = id(n); row[1] = "Syntetická oblast"; row[2] = `Syntetický prvek ${n}`; row[3] = "Syntetické umístění";
  row[4] = ["Vysoká", "Střední", "Nízká"][n % 3]; row[5] = "Nezjištěno";
  for (const [col, v] of Object.entries(overrides)) row[col.charCodeAt(0) - 65] = v;
  return row;
}
const reservedRow = (n: number): CellValue[] => { const r = blank(23); r[0] = id(n); return r; };

function referenceWorkbook(opts: { register?: CellValue[][]; plan?: CellValue[][] } = {}): Workbook {
  const register = opts.register ?? [...Array.from({ length: 21 }, (_, i) => named(i + 1)), ...[22, 23, 24, 25].map(reservedRow)];
  return {
    sheets: [
      { name: "Závazný rámec", rows: [["Návrh rámce"]] },
      registerSheet(register),
      planSheet(opts.plan),
      // Přehled obsahuje uložené výsledky vzorců; nesmí se importovat jako zjištění.
      { name: "Přehled", rows: [[], [], [], ["Identifikátorů", 25], ["Prvků", 21], ["Náklady", 0]] },
      { name: "Číselník", rows: [["Číselník"]] },
    ],
  };
}

const codes = (r: ReturnType<typeof dryRunImport>) => r.findings.map((f) => `${f.severity}:${f.code}:${f.sheet}:${f.row ?? ""}:${f.column ?? ""}`);

describe("TEC-01 suchý import – referenční tvar zdroje", () => {
  it("vrátí 25 ID, 21 prvků, 4 rezervy, 0 akcí a nic nezapisuje", () => {
    const r = dryRunImport(referenceWorkbook());
    expect(r.findings).toEqual([]);
    expect(r.canCommit).toBe(true);
    expect(r.writes).toBe(0);
    expect(r.summary).toMatchObject({
      identifiers: 25, namedAssets: 21, reserved: 4, duplicateIds: 0,
      explicitUnknownCondition: 21, missingCondition: 0, repairActions: 0, filledEstimates: 0, errors: 0,
    });
    expect(r.reserved.map((x) => x.externalId)).toEqual(["T-022", "T-023", "T-024", "T-025"]);
    expect(r.diff.every((d) => d.kind === "create")).toBe(true);
  });

  it("zachová ID, převede slovníky a neznámý stav nenormalizuje na A", () => {
    const r = dryRunImport(referenceWorkbook());
    const first = r.assets[0];
    expect(first.row).toBe(4);
    expect(first.values).toMatchObject({ external_id: "T-001", criticality: "medium", condition: "unknown", estimated_cost: null, source_date: null });
    expect(first.raw.F).toBe("Nezjištěno");
  });

  it("vzorce Přehledu ani kontextové listy nevytvoří technická zjištění", () => {
    const r = dryRunImport(referenceWorkbook());
    expect(r.assets.some((a) => a.values.external_id === "Identifikátorů")).toBe(false);
    expect(r.findings.filter((f) => f.sheet === "Přehled")).toEqual([]);
  });
});

describe("TEC-01 konkrétní chyby s listem a řádkem, žádná tichá náhrada", () => {
  it("neznámá hodnota slovníku je chyba na přesné buňce", () => {
    const r = dryRunImport(referenceWorkbook({ register: [named(1), named(2, { F: "F – havarijní" })] }));
    expect(r.canCommit).toBe(false);
    expect(codes(r)).toContain("error:invalid_value:Technický registr:5:F");
  });

  it("duplicitní ID blokuje a neuplatní pravidlo poslední vyhrává", () => {
    const r = dryRunImport(referenceWorkbook({ register: [named(1), named(1, { C: "Jiný název" })] }));
    expect(r.canCommit).toBe(false);
    expect(r.summary.duplicateIds).toBe(1);
    expect(r.assets.map((a) => a.values.name)).toEqual(["Syntetický prvek 1"]);
    expect(codes(r)).toContain("error:id_duplicate:Technický registr:5:A");
  });

  it("řádek s obsahem bez ID je chyba; prvek bez názvu také", () => {
    const noId = named(3); noId[0] = null;
    const noName = named(4); noName[2] = null;
    const r = dryRunImport(referenceWorkbook({ register: [noId, noName] }));
    expect(codes(r)).toEqual(expect.arrayContaining(["error:id_missing:Technický registr:4:A", "error:name_missing:Technický registr:5:C"]));
  });

  it("neplatný odkaz plánu a odkaz na rezervu jsou chyby", () => {
    const action = (aid: string, ref: string) => { const r = blank(14); r[0] = aid; r[1] = ref; r[2] = "Syntetická akce"; return r; };
    const r = dryRunImport(referenceWorkbook({
      register: [named(1), reservedRow(2)],
      plan: [action("A-1", "T-001"), action("A-2", "T-999"), action("A-3", "T-002"), action("A-1", "T-001")],
    }));
    expect(r.summary.repairActions).toBe(1);
    expect(codes(r)).toEqual(expect.arrayContaining([
      "error:asset_ref_invalid:Plán oprav:5:B", "error:asset_ref_invalid:Plán oprav:6:B", "error:id_duplicate:Plán oprav:7:A",
    ]));
    expect(r.findings.find((f) => f.row === 6)?.message).toContain("rezerva");
  });

  it("Sledovat je v registru povoleno, v plánu oprav ne", () => {
    const action = blank(14); action[0] = "A-1"; action[1] = "T-001"; action[2] = "Akce"; action[4] = "Sledovat";
    const r = dryRunImport(referenceWorkbook({ register: [named(1, { P: "Sledovat" })], plan: [action] }));
    expect(r.assets[0].values.technical_priority).toBe("monitor");
    expect(codes(r)).toEqual(["error:invalid_value:Plán oprav:4:E"]);
  });

  it("chybějící nebo změněná hlavička je chyba struktury a řádky se nečtou", () => {
    const wb = referenceWorkbook();
    wb.sheets[1].rows[2][17] = "Odhad nákladů (Kč)";
    const r = dryRunImport(wb);
    expect(codes(r)).toEqual(["error:header_mismatch:Technický registr:3:R"]);
    expect(r.assets).toEqual([]);
  });

  it("chybějící list registru je chyba", () => {
    const wb = referenceWorkbook();
    wb.sheets.splice(1, 1);
    expect(codes(dryRunImport(wb))).toContain("error:sheet_missing:Technický registr::");
  });
});

describe("TEC-01 hodnoty: prázdné ≠ 0, data, roky, pomlčky", () => {
  it("prázdný odhad je null, 0 je nula a záporný je chyba", () => {
    const r = dryRunImport(referenceWorkbook({ register: [named(1), named(2, { R: 0 }), named(3, { R: -5 })] }));
    expect(r.assets.map((a) => a.values.estimated_cost)).toEqual([null, 0, null]);
    expect(r.summary.filledEstimates).toBe(1);
    expect(codes(r)).toEqual(["error:invalid_value:Technický registr:6:R"]);
  });

  it("sériové číslo Excelu a jednoznačný text převede na datum, nejednoznačný text do karantény", () => {
    const r = dryRunImport(referenceWorkbook({
      register: [named(1, { I: 45658 }), named(2, { I: "7. 11. 2026" }), named(3, { I: "11/07/26" }), named(4, { J: "2026-02-30" })],
    }));
    expect(r.assets[0].values.source_date).toBe("2025-01-01");
    expect(r.assets[1].values.source_date).toBe("2026-11-07");
    expect(codes(r)).toEqual(["error:invalid_value:Technický registr:6:I", "error:invalid_value:Technický registr:7:J"]);
  });

  it("rok zásahu bez popisu jen varuje, nezaloží událost", () => {
    const r = dryRunImport(referenceWorkbook({ register: [named(1, { N: 2019 })] }));
    expect(r.canCommit).toBe(true);
    expect(codes(r)).toEqual(["warning:year_without_summary:Technický registr:4:N"]);
  });

  it("jiná pomlčka projde jen přes alias tabulku a je v protokolu", () => {
    const r = dryRunImport(referenceWorkbook({ register: [named(1, { F: "D - špatný", Q: "1-3 roky" })] }));
    expect(r.assets[0].values).toMatchObject({ condition: "D", intervention_horizon: "h1_3" });
    expect(codes(r)).toEqual(["warning:dash_alias:Technický registr:4:F", "warning:dash_alias:Technický registr:4:Q"]);
  });

  it("Unicode NFD a okrajové mezery se normalizují bez změny významu", () => {
    const r = dryRunImport(referenceWorkbook({ register: [named(1, { E: "  Vysoká ".normalize("NFD"), F: "Nezjištěno".normalize("NFD") })] }));
    expect(r.findings).toEqual([]);
    expect(r.assets[0].values).toMatchObject({ criticality: "high", condition: "unknown" });
  });
});

describe("TEC-01 diff proti dříve převzatým prvkům", () => {
  it("rozliší unchanged, update a conflict; chybějící prvek nemaže", () => {
    const base = dryRunImport(referenceWorkbook({ register: [named(1), named(2), named(3)] }));
    const hash = (i: number) => base.assets[i].hash;
    const changed = dryRunImport(
      referenceWorkbook({ register: [named(1), named(2, { G: "Nový popis" }), named(3, { G: "Jiný popis" }), named(5)] }),
      [
        { externalId: "T-001", sourceRowHash: hash(0), modifiedSinceImport: true },
        { externalId: "T-002", sourceRowHash: hash(1), modifiedSinceImport: false },
        { externalId: "T-003", sourceRowHash: hash(2), modifiedSinceImport: true },
        { externalId: "T-004", sourceRowHash: "deadbeef", modifiedSinceImport: false },
      ],
    );
    expect(changed.diff.map((d) => `${d.externalId}:${d.kind}`)).toEqual(["T-001:unchanged", "T-002:update", "T-003:conflict", "T-005:create"]);
    expect(codes(changed)).toEqual(["warning:asset_absent:Technický registr::"]);
    expect(changed.writes).toBe(0);
  });

  it("stejný vstup dává stejný výsledek (idempotentní suchý běh)", () => {
    expect(dryRunImport(referenceWorkbook())).toEqual(dryRunImport(referenceWorkbook()));
  });
});
