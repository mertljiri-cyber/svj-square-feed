import { PLAN_COLUMNS, REGISTER_COLUMNS } from "../dictionaries";
import type { CellValue, Sheet, Workbook } from "../dryRun";

// Syntetický sešit se stejnou strukturou jako referenční zdroj (21 pojmenovaných prvků, 4 rezervy,
// prázdný Plán oprav, formátované prázdné řádky). Neobsahuje skutečná data SVJ.
export const blank = (n: number): CellValue[] => Array.from({ length: n }, () => null);

export function registerSheet(dataRows: CellValue[][]): Sheet {
  const rows: CellValue[][] = [["Syntetický registr"], [], REGISTER_COLUMNS.map((c) => c.header), ...dataRows];
  while (rows.length < 196) rows.push(blank(23)); // formátovaný rozsah do W196
  return { name: "Technický registr", rows };
}

export function planSheet(dataRows: CellValue[][] = []): Sheet {
  const rows: CellValue[][] = [["Plán oprav"], [], PLAN_COLUMNS.map((c) => c.header), ...dataRows];
  while (rows.length < 200) rows.push(blank(14));
  return { name: "Plán oprav", rows };
}

export const id = (n: number) => `T-${String(n).padStart(3, "0")}`;
export function named(n: number, overrides: Record<string, CellValue> = {}): CellValue[] {
  const row = blank(23);
  row[0] = id(n); row[1] = "Syntetická oblast"; row[2] = `Syntetický prvek ${n}`; row[3] = "Syntetické umístění";
  row[4] = ["Vysoká", "Střední", "Nízká"][n % 3]; row[5] = "Nezjištěno";
  for (const [col, v] of Object.entries(overrides)) row[col.charCodeAt(0) - 65] = v;
  return row;
}
export const reservedRow = (n: number): CellValue[] => { const r = blank(23); r[0] = id(n); return r; };

export function referenceWorkbook(opts: { register?: CellValue[][]; plan?: CellValue[][] } = {}): Workbook {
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

