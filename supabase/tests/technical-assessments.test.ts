import { createHash } from "node:crypto";
import { beforeAll, describe, expect, it } from "vitest";
import { dryRunImport } from "../../src/features/technical-import/dryRun";
import { MAPPING_VERSION, toStagePayload } from "../../src/features/technical-import/stagePayload";
import { named, referenceWorkbook } from "../../src/features/technical-import/testing/syntheticWorkbook";
import { expectDbError } from "./helpers/db";
import { buildWorld, membershipId, type World } from "./helpers/fixtures";

// TEC-03 / T-TEC-05: karta prvku, hodnocení A–E jen s datem a důkazem, plán ověření, role.
let w: World;
let techWriter: string; // technical + technical:write (navrhuje)
let techApprover: string; // technical + technical:approve (potvrzuje)
const assets: Record<string, string> = {};

const today = () => new Date().toISOString().slice(0, 10);
const tomorrow = () => new Date(Date.now() + 86400000).toISOString().slice(0, 10);

async function member(email: string, role: string, grants: string[]) {
  const user = await w.db.createUser(email);
  const inv = await w.db.rpc<{ token: string }>(w.boardA, "public.create_invitation($1, $2, $3)", [w.orgA, email, role]);
  const acc = await w.db.rpc<{ membership_id: string }>(user, "public.accept_invitation($1)", [inv.token]);
  await w.db.rpc(w.boardA, "public.set_membership_status($1, 'active', 1)", [acc.membership_id]);
  for (const g of grants) await w.db.rpc(w.boardA, "public.grant_scope($1, 'technical', $2)", [await membershipId(w.db, w.orgA, user), g]);
  return user;
}

async function readyDocument(audience: string, org = w.orgA, board = w.boardA) {
  const doc = await w.db.rpc<string>(board, "public.create_document($1,'Syntetický protokol','revize',null,null,$2)", [org, audience]);
  const v = await w.db.rpc<{ version_id: string; object_key: string }>(board,
    "public.begin_upload($1,'protokol.pdf','application/pdf',10,$2)", [doc, createHash("sha256").update(doc).digest("hex")]);
  await w.db.q(board, "insert into storage.objects (bucket_id,name,owner,metadata) values ('documents',$1,auth.uid(),'{\"size\":10,\"mimetype\":\"application/pdf\"}')", [v.object_key]);
  await w.db.rpc(board, "public.complete_upload($1)", [v.version_id]);
  const [{ row_version }] = await w.db.admin<{ row_version: number }>("select row_version from public.documents where id=$1", [doc]);
  await w.db.rpc(board, "public.publish_version($1,$2,$3)", [doc, v.version_id, row_version]);
  return { doc, version: v.version_id };
}

const propose = (user: string | null, asset: string, condition: string | null, verified: string | null = today()) =>
  w.db.rpc<string>(user, "public.propose_assessment($1, $2, 'Syntetické zjištění', 'Syntetická prohlídka', null, $3, 'Syntetický technik', 'high')",
    [asset, condition, verified]);
const version = async (id: string) =>
  (await w.db.admin<{ row_version: number }>("select row_version from public.technical_assessments where id = $1", [id]))[0].row_version;
const confirm = async (user: string | null, id: string) => w.db.rpc<{ superseded: number }>(user, "public.confirm_assessment($1, $2)", [id, await version(id)]);
const attach = (user: string | null, id: string, versionId: string) => w.db.rpc(user, "public.attach_assessment_evidence($1, $2)", [id, versionId]);
type Card = {
  display: { state: string; condition?: string }; can_propose: boolean; can_confirm: boolean;
  assessments: { id: string; approval_state: string; condition: string | null; evidence: unknown[] }[];
  followups: { id: string; missing: string[]; overdue: boolean; row_version: number }[];
};
const card = (user: string, asset: string) => w.db.rpc<Card>(user, "public.technical_asset_card($1)", [asset]);

beforeAll(async () => {
  w = await buildWorld();
  await w.db.admin("insert into storage.buckets (id,name) values ('documents','documents') on conflict do nothing");
  techWriter = await member("tech.writer.a@example.test", "technical", ["write"]);
  techApprover = await member("tech.approver.a@example.test", "technical", ["approve"]);
  const rows = toStagePayload(dryRunImport(referenceWorkbook({ register: [named(1), named(2), named(3), named(4, { F: null })] })));
  const staged = await w.db.rpc<{ batch_id: string; row_version: number }>(w.boardA,
    "public.stage_technical_import($1, $2, $3, null, $4::jsonb)", [w.orgA, "c".repeat(64), MAPPING_VERSION, JSON.stringify(rows)]);
  await w.db.rpc(w.boardA, "public.commit_technical_import($1, $2::text[], $3)", [staged.batch_id, ["T-001", "T-002", "T-003", "T-004"], staged.row_version]);
  for (const r of await w.db.admin<{ id: string; external_id: string }>("select id, external_id from public.technical_assets"))
    assets[r.external_id] = r.id;
  // Prvek bez jakéhokoli hodnocení (ručně založený provozně; aplikační cesta přijde s dalšími kartami).
  const [{ id }] = await w.db.admin<{ id: string }>("insert into public.technical_assets (organization_id, external_id, name, import_row_version) values ($1, 'T-099', 'Syntetický prvek bez hodnocení', 1) returning id", [w.orgA]);
  assets["T-099"] = id;
});

describe("TEC-03 rozlišení stavů", () => {
  it("Nezjištěno, chybějící hodnocení a A–E jsou v přehledu odlišné", async () => {
    const reg = await w.db.rpc<{ external_id: string; display: { state: string } }[]>(w.ownerA, "public.technical_register($1)", [w.orgA]);
    const byId = Object.fromEntries(reg.map((r) => [r.external_id, r.display.state]));
    expect(byId).toMatchObject({ "T-001": "unknown", "T-004": "missing", "T-099": "missing" });
    await expectDbError(w.db.rpc(w.ownerB, "public.technical_register($1)", [w.orgA]), "PT403");
    await expectDbError(w.db.rpc(null, "public.technical_register($1)", [w.orgA]), "42501");
  });
});

describe("TEC-03 potvrzení hodnocení", () => {
  it("vlastník nenavrhne ani nepotvrdí; technik navrhne, ale nepotvrdí; schvalovatel potvrdí s datem a důkazem", async () => {
    await expectDbError(propose(w.ownerA, assets["T-001"], "C"), "PT403");
    await expectDbError(propose(w.technicalA, assets["T-001"], "C"), "PT403"); // technik bez delegace
    const draft = await propose(techWriter, assets["T-001"], "C");
    await expectDbError(confirm(techWriter, draft), "PT403");
    await expectDbError(confirm(w.ownerA, draft), "PT404");
    await expectDbError(confirm(w.boardB, draft), "PT404");
    // Bez důkazu nelze potvrdit ani výborem.
    await expectDbError(confirm(techApprover, draft), "PT422");
    const { version: v } = await readyDocument("board");
    // Technik dokument „jen pro výbor“ nečte, takže ho nemůže připojit; výbor ano.
    await expectDbError(attach(techWriter, draft, v), "PT404");
    await attach(w.boardA, draft, v);
    // Schvalovatel jej také nečte: nemůže potvrzovat na základě podkladu, který nevidí.
    await expectDbError(confirm(techApprover, draft), "PT422");
    const shared = await readyDocument("owners");
    await attach(techWriter, draft, shared.version);
    const res = await confirm(techApprover, draft);
    expect(res.superseded).toBe(1); // importované „Nezjištěno“ jde do historie
    const c = await card(w.ownerA, assets["T-001"]);
    expect(c.display).toMatchObject({ state: "confirmed", condition: "C" });
    expect(c.assessments.map((a) => a.approval_state)).toEqual(["confirmed", "superseded"]);
    expect(c.can_confirm).toBe(false);
    // Vazba nerozšiřuje přístup do archivu: vlastník vidí jen důkaz z dokumentu pro vlastníky.
    expect(c.assessments[0].evidence).toEqual([{ document_id: shared.doc, version_id: shared.version }]);
    expect((await card(w.boardA, assets["T-001"])).assessments[0].evidence).toHaveLength(2);
    expect(await w.db.admin("select 1 from public.audit_events where action = 'technical_assessment.confirmed' and object_id = $1", [draft])).toHaveLength(1);
  });

  it("potvrzení A–E bez data fyzického ověření, Nezjištěno nebo prázdný stav se odmítne", async () => {
    const { version: v } = await readyDocument("owners");
    for (const [condition, verified] of [["B", null], ["unknown", today()], [null, today()]] as const) {
      const draft = await propose(w.boardA, assets["T-002"], condition, verified);
      await attach(w.boardA, draft, v);
      await expectDbError(confirm(w.boardA, draft), "PT422");
    }
    await expectDbError(propose(w.boardA, assets["T-002"], "B", tomorrow()), "PT422");
    await expectDbError(propose(w.boardA, assets["T-002"], "F"), "PT422");
    expect((await card(w.ownerA, assets["T-002"])).display.state).toBe("unknown");
  });

  it("důkaz musí být připravená čitelná verze téhož SVJ", async () => {
    const draft = await propose(w.boardA, assets["T-003"], "B");
    const foreign = await readyDocument("owners", w.orgB, w.boardB);
    await expectDbError(attach(w.boardA, draft, foreign.version), "PT404");
    const restricted = await readyDocument("board");
    await expectDbError(attach(w.ownerA, draft, restricted.version), "PT404");
    await expectDbError(attach(null, draft, restricted.version), "42501");
  });

  it("potvrzené hodnocení je neměnné; nové potvrzení vytvoří další historickou verzi", async () => {
    const [confirmed] = await w.db.admin<{ id: string }>("select id from public.technical_assessments where asset_id = $1 and approval_state = 'confirmed'", [assets["T-001"]]);
    await expectDbError(w.db.rpc(w.boardA, "public.update_assessment_draft($1, 'A', null, null, null, $2, null, null, $3)",
      [confirmed.id, today(), await version(confirmed.id)]), "PT409");
    await expectDbError(w.db.admin("update public.technical_assessments set condition = 'A' where id = $1", [confirmed.id]), "PT403");
    await expectDbError(w.db.admin("delete from public.technical_assessments where id = $1", [confirmed.id]), "PT403");
    await expectDbError(w.db.q(w.boardA, "update public.technical_assessments set condition = 'A'"), "42501");

    const second = await propose(w.boardA, assets["T-001"], "D");
    const { version: v } = await readyDocument("owners");
    await attach(w.boardA, second, v);
    expect((await confirm(w.boardA, second)).superseded).toBe(1);
    const states = (await card(w.boardA, assets["T-001"])).assessments.map((a) => `${a.condition}:${a.approval_state}`);
    expect(states).toEqual(["D:confirmed", "C:superseded", "unknown:superseded"]);
  });

  it("rozpracovaný návrh vidí jen správci registru; zastaralá verze návrhu je konflikt", async () => {
    const draft = await propose(techWriter, assets["T-003"], "A");
    expect((await card(w.ownerA, assets["T-003"])).assessments.some((a) => a.id === draft)).toBe(false);
    expect(await w.db.q(w.ownerA, "select id from public.technical_assessments where id = $1", [draft])).toEqual([]);
    expect((await card(techWriter, assets["T-003"])).assessments.some((a) => a.id === draft)).toBe(true);
    const v = await version(draft);
    await w.db.rpc(techWriter, "public.update_assessment_draft($1, 'B', 'Upřesněno', null, null, $2, null, 'medium', $3)", [draft, today(), v]);
    await expectDbError(w.db.rpc(techWriter, "public.update_assessment_draft($1, 'C', null, null, null, $2, null, null, $3)", [draft, today(), v]), "PT409");
  });

  it("návrh hodnocení po importu způsobí při reimportu konflikt (ruční práce se nepřepíše)", async () => {
    const [{ source_row_hash }] = await w.db.admin<{ source_row_hash: string }>("select source_row_hash from public.technical_assets where id = $1", [assets["T-003"]]);
    const changed = toStagePayload(dryRunImport(referenceWorkbook({ register: [named(3, { G: "Nový popis ze sešitu" })] })));
    const staged = await w.db.rpc<{ summary: { diff: Record<string, number> } }>(w.boardA,
      "public.stage_technical_import($1, $2, $3, null, $4::jsonb)", [w.orgA, "d".repeat(64), MAPPING_VERSION, JSON.stringify(changed)]);
    expect(source_row_hash).not.toBe(changed[0].row_hash);
    expect(staged.summary.diff).toMatchObject({ conflict: 1 });
  });
});

describe("TEC-03 plán ověření", () => {
  it("neúplný krok lze uložit a chybějící údaje zůstanou viditelné; doplnění je verzované", async () => {
    await expectDbError(w.db.rpc(w.ownerA, "public.save_asset_followup($1, null, 'x', null, null, null, null, null, null, null)", [assets["T-099"]]), "PT403");
    const first = await w.db.rpc<{ id: string; row_version: number; missing: string[] }>(techWriter,
      "public.save_asset_followup($1, null, null, 'Prohlídka odborníkem', null, null, 'P3', null, null, null)", [assets["T-099"]]);
    expect(first.missing).toEqual(["due_on", "responsible", "verification_method"]);
    const reg = await w.db.rpc<{ external_id: string; followups_missing_data: number; has_verification_plan: boolean }[]>(w.ownerA, "public.technical_register($1)", [w.orgA]);
    expect(reg.find((r) => r.external_id === "T-099")).toMatchObject({ followups_missing_data: 1, has_verification_plan: true });

    const done = await w.db.rpc<{ row_version: number; missing: string[]; overdue: boolean }>(techWriter,
      "public.save_asset_followup($1, $2, 'Vizuální prohlídka', 'Prohlídka odborníkem', 'Syntetický technik', '2020-01-01', 'P3', 'planned', null, $3)",
      [assets["T-099"], first.id, first.row_version]);
    expect(done).toMatchObject({ missing: [], overdue: true, row_version: first.row_version + 1 });
    await expectDbError(w.db.rpc(techWriter, "public.save_asset_followup($1, $2, 'x', null, null, null, null, null, null, $3)",
      [assets["T-099"], first.id, first.row_version]), "PT409");
    await expectDbError(w.db.rpc(techWriter, "public.save_asset_followup($1, null, null, null, null, null, 'P9', null, null, null)", [assets["T-099"]]), "PT422");
    const c = await card(w.ownerA, assets["T-099"]);
    expect(c.followups).toHaveLength(1);
    expect(c.can_propose).toBe(false);
    await expectDbError(w.db.q(w.boardA, "delete from public.asset_followups"), "42501");
  });
});
