import { createHash } from "node:crypto";
import { beforeAll, describe, expect, it } from "vitest";
import { dryRunImport, type ExistingAsset } from "../../src/features/technical-import/dryRun";
import { MAPPING_VERSION, toStagePayload, type StageRow } from "../../src/features/technical-import/stagePayload";
import { blank, named, referenceWorkbook, reservedRow } from "../../src/features/technical-import/testing/syntheticWorkbook";
import { expectDbError } from "./helpers/db";
import { buildWorld, membershipId, type World } from "./helpers/fixtures";

// TEC-02 / T-TEC-02, T-TEC-03: potvrzený import, idempotence, konflikty a návrat.
// Syntetický sešit (21 prvků + 4 rezervy) prochází skutečným klientským suchým importem a pak RPC.

let w: World;
let techWriter: string;
let seq = 0;
const sha = () => createHash("sha256").update(`synteticky-sesit-${++seq}`).digest("hex");

type Staged = { batch_id: string; status: string; duplicate: boolean; row_version: number; summary: Record<string, unknown> };
type Committed = { created: string[]; updated: string[]; unchanged: string[]; excluded: string[]; reserved: string[]; duplicate: boolean };

const stage = (user: string | null, rows: StageRow[], source = sha(), org = w.orgA) =>
  w.db.rpc<Staged>(user, "public.stage_technical_import($1, $2, $3, 'syntheticky.xlsx', $4::jsonb)", [org, source, MAPPING_VERSION, JSON.stringify(rows)]);
const commit = (user: string, batch: Staged, selected: string[], version = batch.row_version) =>
  w.db.rpc<Committed>(user, "public.commit_technical_import($1, $2::text[], $3)", [batch.batch_id, selected, version]);
const revert = async (user: string, batchId: string) => {
  const [b] = await w.db.admin<{ row_version: number }>("select row_version from public.import_batches where id = $1", [batchId]);
  return w.db.rpc<{ reverted: string[]; not_reverted: { external_id: string; reason: string }[] }>(
    user, "public.revert_technical_import($1, $2)", [batchId, b.row_version]);
};
const assetIds = (rows: StageRow[]) => rows.filter((r) => r.kind !== "reserved").map((r) => r.external_id);
const count = async (table: string, org = w.orgA) =>
  Number((await w.db.admin<{ n: string }>(`select count(*) as n from public.${table} where organization_id = $1`, [org]))[0].n);

/** Čistý stav registru mezi scénáři (provozní úklid, ne aplikační cesta). */
async function resetRegister() {
  await w.db.admin("delete from public.technical_assets where organization_id = $1", [w.orgA]);
  await w.db.admin("delete from public.import_batches where organization_id = $1", [w.orgA]);
}

beforeAll(async () => {
  w = await buildWorld();
  const { db, boardA, orgA } = w;
  techWriter = await db.createUser("tech.writer.a@example.test");
  const inv = await db.rpc<{ token: string }>(boardA, "public.create_invitation($1, $2, 'technical')", [orgA, "tech.writer.a@example.test"]);
  const acc = await db.rpc<{ membership_id: string }>(techWriter, "public.accept_invitation($1)", [inv.token]);
  await db.rpc(boardA, "public.set_membership_status($1, 'active', 1)", [acc.membership_id]);
  await db.rpc(boardA, "public.grant_scope($1, 'technical', 'write')", [await membershipId(db, orgA, techWriter)]);
});

const referencePayload = () => toStagePayload(dryRunImport(referenceWorkbook()));

describe("TEC-02 oprávnění", () => {
  it("staging smí výbor a technik s delegací technical:write; vlastník, technik bez delegace, cizí SVJ a anon ne", async () => {
    const rows = referencePayload();
    await expectDbError(stage(w.ownerA, rows), "PT403");
    await expectDbError(stage(w.technicalA, rows), "PT403");
    await expectDbError(stage(w.boardB, rows), "PT403");
    await expectDbError(stage(w.suspendedA, rows), "PT403");
    await expectDbError(stage(null, rows), "42501");
    const staged = await stage(techWriter, rows);
    expect(staged.status).toBe("staged");
    await resetRegister();
  });

  it("delegaci technical uděluje jen výbor", async () => {
    await expectDbError(w.db.rpc(w.ownerA, "public.grant_scope($1, 'technical', 'write')", [await membershipId(w.db, w.orgA, w.ownerA)]), "PT403");
  });

  it("raw protokol importu čtou jen importéři; převzatý registr čtou aktivní členové téhož SVJ", async () => {
    const rows = referencePayload();
    const staged = await stage(w.boardA, rows);
    await commit(w.boardA, staged, assetIds(rows));
    expect(await w.db.q(w.ownerA, "select * from public.import_rows")).toEqual([]);
    expect(await w.db.q(w.ownerA, "select * from public.import_batches")).toEqual([]);
    expect((await w.db.q(techWriter, "select id from public.import_rows")).length).toBe(25);
    expect((await w.db.q(w.ownerA, "select id from public.technical_assets")).length).toBe(21);
    expect(await w.db.q(w.ownerB, "select id from public.technical_assets")).toEqual([]);
    expect(await w.db.q(w.boardB, "select id from public.import_rows")).toEqual([]);
    expect(await w.db.q(w.suspendedA, "select id from public.technical_assets")).toEqual([]);
    await expectDbError(w.db.q(null, "select id from public.technical_assets"), "42501");
    await resetRegister();
  });

  it("přímý zápis do registru i protokolu je zakázán i výboru", async () => {
    await expectDbError(w.db.q(w.boardA, "insert into public.technical_assets (organization_id, external_id, name) values ($1, 'T-900', 'x')", [w.orgA]), "42501");
    await expectDbError(w.db.q(w.boardA, "update public.import_batches set status = 'committed'"), "42501");
    await expectDbError(w.db.q(w.boardA, "delete from public.repair_actions"), "42501");
  });
});

describe("TEC-02 staging: protokol bez doménového zápisu", () => {
  it("referenční tvar: 25 ID, 21 prvků, 4 rezervy, 0 akcí; registr zůstane prázdný", async () => {
    const staged = await stage(w.boardA, referencePayload());
    expect(staged.summary).toMatchObject({ identifiers: 25, named_assets: 21, reserved: 4, repair_actions: 0,
      explicit_unknown_condition: 21, missing_condition: 0, filled_estimates: 0, diff: { create: 21, update: 0, unchanged: 0, conflict: 0 } });
    expect(await count("technical_assets")).toBe(0);
    expect(await count("technical_assessments")).toBe(0);
    await resetRegister();
  });

  it("stejný zdroj a mapování vrátí existující batch; jiný obsah pod stejným hashem je konflikt", async () => {
    const source = sha();
    const rows = referencePayload();
    const first = await stage(w.boardA, rows, source);
    const again = await stage(w.boardA2, rows, source);
    expect(again).toMatchObject({ batch_id: first.batch_id, duplicate: true });
    const tampered = rows.map((r) => (r.external_id === "T-001" ? { ...r, row_hash: "00000000" } : r));
    await expectDbError(stage(w.boardA, tampered, source), "PT409");
    expect(Number((await w.db.admin<{ n: string }>("select count(*) as n from public.import_batches where source_sha256 = $1", [source]))[0].n)).toBe(1);
    await resetRegister();
  });

  it("server znovu validuje řádky a při chybě nezaloží nic (klientovi se nevěří)", async () => {
    const rows = referencePayload();
    const mutate = (fn: (r: StageRow) => StageRow) => rows.map((r) => (r.external_id === "T-002" ? fn(structuredClone(r)) : r));
    const bad: StageRow[][] = [
      mutate((r) => ({ ...r, values: { ...r.values, condition: "Z" } })),
      mutate((r) => ({ ...r, values: { ...r.values, source_date: "2026-02-30" } })),
      mutate((r) => ({ ...r, values: { ...r.values, estimated_cost: -1 } })),
      mutate((r) => ({ ...r, values: { ...r.values, estimated_cost: "100" as unknown as number } })),
      mutate((r) => ({ ...r, values: { ...r.values, name: null } })),
      mutate((r) => ({ ...r, external_id: "T-2" })),
      mutate((r) => ({ ...r, external_id: "T-001" })),
      mutate((r) => ({ ...r, kind: "repair_action" as const })),
    ];
    for (const rowsBad of bad) await expectDbError(stage(w.boardA, rowsBad), "PT422");
    expect(await count("import_batches")).toBe(0);
  });

  it("akce plánu musí odkazovat na prvek, ne na rezervu", async () => {
    const action = (ref: string) => { const r = blank(14); r[0] = "A-1"; r[1] = ref; r[2] = "Syntetická akce"; return r; };
    const ok = toStagePayload(dryRunImport(referenceWorkbook({ register: [named(1), reservedRow(2)], plan: [action("T-001")] })));
    const toReserved = ok.map((r) => (r.kind === "repair_action" ? { ...r, values: { ...r.values, asset_external_id: "T-002" } } : r));
    await expectDbError(stage(w.boardA, toReserved), "PT422");
    expect(await count("import_batches")).toBe(0);
  });
});

describe("TEC-02 potvrzení: 21 návrhů, rezervy v protokolu, idempotence", () => {
  it("převezme 21 prvků se zachovanými ID jako návrhy; nic nevymýšlí", async () => {
    const rows = referencePayload();
    const staged = await stage(w.boardA, rows);
    const res = await commit(w.boardA, staged, assetIds(rows));
    expect(res.created).toHaveLength(21);
    expect(res.reserved).toEqual(["T-022", "T-023", "T-024", "T-025"]);
    const assets = await w.db.q<{ external_id: string; record_state: string }>(w.boardA,
      "select external_id, record_state from public.technical_assets order by external_id");
    expect(assets.map((a) => a.external_id)).toEqual(Array.from({ length: 21 }, (_, i) => `T-${String(i + 1).padStart(3, "0")}`));
    expect(new Set(assets.map((a) => a.record_state))).toEqual(new Set(["draft"]));
    const assessments = await w.db.admin<{ condition: string; approval_state: string; source_date: string | null; physically_verified_on: string | null }>(
      "select condition, approval_state, source_date, physically_verified_on from public.technical_assessments where organization_id = $1", [w.orgA]);
    expect(assessments).toHaveLength(21);
    expect(assessments.every((a) => a.condition === "unknown" && a.approval_state === "imported" && a.source_date === null && a.physically_verified_on === null)).toBe(true);
    // Žádné prázdné úkoly, zásahy ani akce oprav.
    expect(await count("asset_followups")).toBe(0);
    expect(await count("maintenance_events")).toBe(0);
    expect(await count("repair_actions")).toBe(0);
    const audit = await w.db.admin("select 1 from public.audit_events where action = 'technical_import.committed' and object_id = $1", [staged.batch_id]);
    expect(audit).toHaveLength(1);
    await resetRegister();
  });

  it("opakované i souběžné potvrzení nevytvoří duplicity a vrátí původní výsledek", async () => {
    const rows = referencePayload();
    const staged = await stage(w.boardA, rows);
    const [a, b] = await Promise.all([commit(w.boardA, staged, assetIds(rows)), commit(w.boardA2, staged, assetIds(rows))]);
    expect([a.duplicate, b.duplicate].sort()).toEqual([false, true]);
    expect(b.created).toEqual(a.created);
    expect(await commit(w.boardA, staged, [])).toMatchObject({ duplicate: true, created: a.created });
    expect(await count("technical_assets")).toBe(21);
    expect(await count("technical_assessments")).toBe(21);
    await resetRegister();
  });

  it("zastaralá row_version, výběr rezervy nebo neznámého řádku jsou odmítnuty", async () => {
    const rows = referencePayload();
    const staged = await stage(w.boardA, rows);
    await expectDbError(commit(w.boardA, staged, assetIds(rows), staged.row_version - 1), "PT409");
    await expectDbError(commit(w.boardA, staged, ["T-022"]), "PT422");
    await expectDbError(commit(w.boardA, staged, ["T-999"]), "PT422");
    await expectDbError(commit(w.ownerA, staged, assetIds(rows)), "PT404");
    expect(await count("technical_assets")).toBe(0);
    await resetRegister();
  });

  it("částečný výběr zapíše vyloučené řádky do protokolu", async () => {
    const rows = referencePayload();
    const staged = await stage(w.boardA, rows);
    const res = await commit(w.boardA, staged, ["T-001", "T-002"]);
    expect(res.created).toEqual(["T-001", "T-002"]);
    expect(res.excluded).toHaveLength(19);
    const decisions = await w.db.admin<{ decision: string; n: string }>(
      "select decision, count(*) as n from public.import_rows where batch_id = $1 group by decision order by decision", [staged.batch_id]);
    expect(decisions.map((d) => `${d.decision}:${d.n}`)).toEqual(["excluded:19", "reserved:4", "selected:2"]);
    await resetRegister();
  });

  it("prázdný odhad ≠ 0 Kč; samotný rok zásahu nevytvoří událost", async () => {
    const rows = toStagePayload(dryRunImport(referenceWorkbook({ register: [
      named(1),
      named(2, { R: 0, O: "Syntetická prohlídka" }),
      named(3, { N: 2019 }),
      named(4, { M: "Syntetická oprava", N: 2018 }),
    ] })));
    const staged = await stage(w.boardA, rows);
    await commit(w.boardA, staged, assetIds(rows));
    const followups = await w.db.admin<{ estimated_cost: string | null; next_step: string }>(
      "select f.estimated_cost, f.next_step from public.asset_followups f where f.organization_id = $1", [w.orgA]);
    expect(followups).toEqual([{ estimated_cost: "0.00", next_step: "Syntetická prohlídka" }]);
    const events = await w.db.admin<{ intervention_year: number; performed_on: string | null }>(
      "select intervention_year, performed_on from public.maintenance_events where organization_id = $1", [w.orgA]);
    expect(events).toEqual([{ intervention_year: 2018, performed_on: null }]);
    await resetRegister();
  });
});

describe("TEC-02 reimport: změněný sešit nepřepíše ruční změnu", () => {
  it("rozliší unchanged / update / conflict; konflikt nejde převzít, ostatní ano", async () => {
    const base = dryRunImport(referenceWorkbook({ register: [named(1), named(2), named(3)] }));
    const rows1 = toStagePayload(base);
    await commit(w.boardA, await stage(w.boardA, rows1), assetIds(rows1));
    // Ruční změna T-003 po importu (zástupně provozní úpravou; editační RPC přinese TEC-03).
    await w.db.admin("update public.technical_assets set location_text = 'Ručně upřesněno' where organization_id = $1 and external_id = 'T-003'", [w.orgA]);

    const existing: ExistingAsset[] = (await w.db.admin<{ external_id: string; source_row_hash: string; modified: boolean }>(
      "select external_id, source_row_hash, row_version <> import_row_version as modified from public.technical_assets where organization_id = $1",
      [w.orgA])).map((r) => ({ externalId: r.external_id, sourceRowHash: r.source_row_hash, modifiedSinceImport: r.modified }));
    const changed = dryRunImport(referenceWorkbook({ register: [named(1), named(2, { G: "Nový syntetický popis" }), named(3, { G: "Jiný popis" }), named(4)] }), existing);
    expect(changed.diff.map((d) => `${d.externalId}:${d.kind}`)).toEqual(["T-001:unchanged", "T-002:update", "T-003:conflict", "T-004:create"]);

    const rows2 = toStagePayload(changed);
    const staged = await stage(w.boardA, rows2);
    expect(staged.summary).toMatchObject({ diff: { create: 1, update: 1, unchanged: 1, conflict: 1 } });
    await expectDbError(commit(w.boardA, staged, ["T-001", "T-002", "T-003", "T-004"]), "PT409");
    const res = await commit(w.boardA, staged, ["T-001", "T-002", "T-004"]);
    expect(res).toMatchObject({ created: ["T-004"], updated: ["T-002"], unchanged: ["T-001"], excluded: ["T-003"] });

    const [t3] = await w.db.admin<{ location_text: string }>("select location_text from public.technical_assets where organization_id = $1 and external_id = 'T-003'", [w.orgA]);
    expect(t3.location_text).toBe("Ručně upřesněno");
    const t2 = await w.db.admin<{ approval_state: string; description: string | null }>(
      `select a.approval_state, a.description from public.technical_assessments a join public.technical_assets t on t.id = a.asset_id
       where t.organization_id = $1 and t.external_id = 'T-002' order by a.created_at, a.approval_state`, [w.orgA]);
    expect(t2.map((x) => x.approval_state).sort()).toEqual(["imported", "superseded"]);
    expect(t2.find((x) => x.approval_state === "imported")?.description).toBe("Nový syntetický popis");
    await resetRegister();
  });
});

describe("TEC-02 návrat importu", () => {
  it("vrátí jen nedotčené návrhy batchu; změněné a navázané prvky ponechá a vyjmenuje", async () => {
    const rows = toStagePayload(dryRunImport(referenceWorkbook({ register: [named(1), named(2), named(30), reservedRow(4)] })));
    const staged = await stage(w.boardA, rows);
    await commit(w.boardA, staged, assetIds(rows));
    await w.db.admin("update public.technical_assets set name = 'Ručně přejmenováno' where organization_id = $1 and external_id = 'T-001'", [w.orgA]);
    // Požadavek navázaný na prvek (události požadavku jsou neměnné, proto T-030 mimo ostatní scénáře).
    await w.db.rpc(w.ownerA, "public.create_request($1, 'defect', 'Syntetická závada', 'Syntetický popis závady', null, 'T-030', null)", [w.orgA]);

    const res = await revert(w.boardA, staged.batch_id);
    expect(res.reverted).toEqual(["T-002"]);
    expect(res.not_reverted.map((x) => x.external_id).sort()).toEqual(["T-001", "T-030"]);
    expect(res.not_reverted.find((x) => x.external_id === "T-030")?.reason).toContain("navazují");

    const remaining = await w.db.admin<{ external_id: string }>("select external_id from public.technical_assets where organization_id = $1 order by 1", [w.orgA]);
    expect(remaining.map((r) => r.external_id)).toEqual(["T-001", "T-030"]);
    const [batch] = await w.db.admin<{ status: string }>("select status from public.import_batches where id = $1", [staged.batch_id]);
    expect(batch.status).toBe("partially_reverted");
    // Protokol zůstává, druhý návrat ani nové potvrzení nejsou možné.
    expect(Number((await w.db.admin<{ n: string }>("select count(*) as n from public.import_rows where batch_id = $1", [staged.batch_id]))[0].n)).toBe(4);
    await expectDbError(revert(w.boardA, staged.batch_id), "PT409");
    await expectDbError(commit(w.boardA, { ...staged, row_version: 99 }, []), "PT409");
    await resetRegister();
  });

  it("nedotčený import se vrátí celý a lze jej nahrát znovu jako nový zdroj", async () => {
    const rows = referencePayload();
    const staged = await stage(w.boardA, rows);
    await commit(w.boardA, staged, assetIds(rows));
    const res = await revert(techWriter, staged.batch_id);
    expect(res.reverted).toHaveLength(21);
    expect(res.not_reverted).toEqual([]);
    expect(await count("technical_assets")).toBe(0);
    expect(await count("technical_assessments")).toBe(0);
    const [batch] = await w.db.admin<{ status: string }>("select status from public.import_batches where id = $1", [staged.batch_id]);
    expect(batch.status).toBe("reverted");
    const again = await stage(w.boardA, rows);
    expect((await commit(w.boardA, again, assetIds(rows))).created).toHaveLength(21);
    await resetRegister();
  });
});
