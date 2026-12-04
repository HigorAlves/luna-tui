// The inbox's area over a real database and the real pipeline: what waits, as the routes say it, gates that move while they are answered, and what imports what.
import { TestPipeline } from "@hardness/testing/pipeline";
import { readFileSync, readdirSync } from "node:fs";
import { join, relative } from "node:path";
import type { PrSnapshot, RepoHealth, SlackSnapshot } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { Bus } from "@hardness/adapters/http";
import { AddInbox1795700000000 } from "@hardness/adapters/persistence";
import { MIGRATIONS } from "@hardness/adapters/persistence";
import { PgTaskStore } from "@hardness/adapters/persistence";
import { Pipeline } from "@hardness/application/pipeline";
import { SlaClocks } from "@hardness/application/inbox";
import { StubStages } from "@hardness/application/pipeline";
import { areaApp } from "@hardness/testing/area-app";
import { freshTestDatabase } from "@hardness/testing/database";
import { pr, slackItem } from "@hardness/testing/inbox-facts";
import { type InboxAreaDeps, inboxArea } from "../inbox.ts";

let db: DataSource;
let pipeline: Pipeline;
let bus: Bus;
beforeAll(async () => {
  db = await freshTestDatabase();
  if (!MIGRATIONS.includes(AddInbox1795700000000)) {
    const runner = db.createQueryRunner();
    await new AddInbox1795700000000().up(runner);
    await runner.release();
  }
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks, task_tombstones, inbox_marks, inbox_conditions, notices, digest_seen, inbox_baseline cascade");
  bus = new Bus();
  pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, hasConfig: () => true });
});

const health = (repo: string, image: Partial<RepoHealth["image"]>): RepoHealth => ({ repo, image: { inUse: "x", base: null, builtAt: null, lastFailure: null, pendingBase: null, ...image }, graph: { on: false, commit: null, behind: null, graphify: null, builtAt: null, building: false, lastFailure: null } });

function area(over: Partial<InboxAreaDeps> = {}) {
  const said: string[] = [];
  const built = inboxArea({
    db, bus, pipeline,
    sla: new SlaClocks({ pipeline, defaults: { gate: 3600, cycle: null } }),
    ticketActions: (row, gate) => [{ id: "approve", allowed: gate !== null, reason: gate === null ? "No gate is open." : null, confirm: row.state === "awaiting_ship" ? "This merges the pull request." : null }],
    repoOf: async (path) => (path === "/r/shop" ? "acme/shop" : null),
    news: { inbox: () => said.push("inbox"), notices: () => said.push("notices") },
    pokeMs: 10,
    ...over,
  });
  return { ...built, ...areaApp(built), said };
}

/** A card at its plan gate, as the pipeline gets it there. */
async function atPlan(title = "a") {
  const task = await pipeline.createTask({ title, repoPath: "/r/shop", description: "d", criteria: ["c"] });
  await pipeline.start(task.id);
  const gate = (await pipeline.glance(task.id)).gate!;
  return { id: task.id, gate: gate.id! };
}

describe("GET /inbox", () => {
  it("says what waits of every part, with the stream's cursor", async () => {
    const { id, gate } = await atPlan("Login page");
    const mcp = { name: "figma", transport: "http" as const, url: "https://x.example.com", credential: { kind: "oauth" as const }, tools: [] };
    const a = area({
      pulls: { snapshot: { prs: [pr("ci_failed")], polledAt: "t", error: null } satisfies PrSnapshot },
      slack: { snapshot: { items: [slackItem("C1:1.2", "decide", "P0", "2020-01-01T00:00:00Z")], polledAt: "t", quiet: false } as unknown as SlackSnapshot },
      tickets: { list: async () => [{ key: "PLAT-1", canonical: { title: "Export" }, drafts: [{ id: "PLAT-1:decline", kind: "decline", status: "waiting", history: [], hash: "h" }] }] as never },
      compliance: { list: async () => [{ id: "change_evidence:acme/app:2026-10", kind: "change_evidence", status: "waiting", title: "October", summary: "s", createdAt: "2026-11-01T00:00:00Z", hash: "h" }] as never },
      repoHealth: async () => [health("/r/shop", { pendingBase: "node:24" }), health("/r/other", { pendingDockerfile: { path: "Dockerfile", key: "dockerfile=sha256:ab", changed: false } }), health("/r/fine", {})],
      mcp: { servers: () => [mcp], loggedIn: async () => false },
    });
    const { status, body } = await a.get("/inbox");
    expect(status).toBe(200);
    expect(body.items.map((i: { key: string }) => i.key).sort()).toEqual([
      "base:acme/shop:base", "base:other:dockerfile", "compliance_draft:change_evidence:acme/app:2026-10", "mcp:figma", "pr:acme/app#12", "slack:C1:1.2", `task:${id}`, "ticket_draft:PLAT-1:decline",
    ]);
    expect(body.items[0].key, "oldest first").toBe("slack:C1:1.2");
    expect(body.seq).toBe(await pipeline.lastSeq());
    expect(body.items.find((i: { taskId: string }) => i.taskId === id)).toMatchObject({ split: "approve", title: "Login page", why: "approve plan", gate: { id: gate, together: true }, actions: [{ id: "approve", allowed: true }] });
    expect(JSON.stringify(body), "no host path").not.toContain("/r/");
    expect((await a.get("/inbox?split=machine")).body.items).toHaveLength(3);
    expect((await a.get("/inbox?split=all")).body.items).toHaveLength(8);
    expect((await a.get("/inbox?split=nope")).status).toBe(400);
  });

  it("a silent stage is stale by its last event, whatever an edit does to its row", async () => {
    const { id } = await atPlan();
    await db.query("update tasks set state = 'implementing', state_since = now() - interval '2 hours' where id = $1", [id]);
    await db.query("update approvals set decision = 'approved' where task_id = $1", [id]);
    await db.query("update events set at = at - interval '1 hour' where task_id = $1", [id]);
    await new PgTaskStore(db).updateTask(id, { title: "renamed just now" });
    const a = area();
    expect((await a.get("/inbox")).body.items[0]).toMatchObject({ key: `task:${id}`, split: "stale", title: "renamed just now" });
    await pipeline.record(id, "stage.note", { note: "still here" });
    expect((await a.get("/inbox")).body.items).toEqual([]);
  });

  it("says when the machine answers an escalation by itself", async () => {
    const { id } = await atPlan();
    await pipeline.decide(id, "approved").catch(() => {});
    await db.query("update approvals set decision = 'approved' where task_id = $1", [id]);
    await db.query("update tasks set state = 'escalated', reason = 'the install failed' where id = $1", [id]);
    const auto = { at: "2026-12-01T10:05:00.000Z", action: "retry", attempt: 1, of: 2 };
    await db.query("insert into approvals (task_id, kind, requested) values ($1, 'escalated', $2)", [id, JSON.stringify({ auto })]);
    expect((await area().get("/inbox?split=failed")).body.items[0]).toMatchObject({ why: "the install failed", gate: { auto, together: false } });
  });
});

describe("PATCH /inbox/{key}", () => {
  it("asks for the rev, takes it once, and says the conflict with the item", async () => {
    const { id } = await atPlan();
    const a = area();
    const path = `/inbox/${encodeURIComponent(`task:${id}`)}`;
    expect(await a.send("PATCH", path, { seen: true })).toMatchObject({ status: 428, body: { error: "precondition_required" } });
    expect(await a.send("PATCH", path, { seen: true }, { "if-match": '"0"' })).toMatchObject({ status: 400 });
    expect(await a.send("PATCH", path, {}, { "if-match": "0" })).toMatchObject({ status: 400 });
    expect(await a.send("PATCH", path, { done: true, more: 1 }, { "if-match": "0" })).toMatchObject({ status: 400 });
    expect(await a.send("PATCH", path, { snoozedUntil: "2999-01-01T00:00:00.000Z" }, { "if-match": "0" })).toMatchObject({ status: 200, body: { rev: 1, snoozedUntil: "2999-01-01T00:00:00.000Z" } });
    expect((await a.get("/inbox")).body.items).toEqual([]);
    expect(await a.send("PATCH", path, { done: true }, { "if-match": "0" })).toMatchObject({ status: 409, body: { error: "stale_rev", current: { key: `task:${id}`, rev: 1 } } });
    expect(await a.send("PATCH", path, { snoozedUntil: null }, { "if-match": "1" })).toMatchObject({ status: 200, body: { rev: 2 } });
    expect(await area().get("/inbox"), "another machine over the same rows").toMatchObject({ body: { items: [{ rev: 2 }] } });
    expect(await a.send("PATCH", "/inbox/task%3Anope", { seen: true }, { "if-match": "0" })).toMatchObject({ status: 404, body: { error: "not_found" } });
  });

  it("takes a key with slashes and a hash in it", async () => {
    const a = area({ pulls: { snapshot: { prs: [pr("ci_failed")], polledAt: "t", error: null } } });
    expect(await a.send("PATCH", `/inbox/${encodeURIComponent("pr:acme/app#12")}`, { seen: true }, { "if-match": "0" })).toMatchObject({ status: 200, body: { key: "pr:acme/app#12" } });
  });
});

describe("POST /inbox/approve-all", () => {
  it("approves the open gates named and leaves one that moved as it is", async () => {
    const [one, two] = [await atPlan("one"), await atPlan("two")];
    const a = area();
    await pipeline.decide(two.id, "sent_back", "again");
    const moved = (await pipeline.glance(two.id)).gate!;
    expect(moved.id).not.toBe(two.gate);
    const { body } = await a.send("POST", "/inbox/approve-all", { split: "approve", gates: [{ taskId: one.id, gate: one.gate }, { taskId: two.id, gate: two.gate }] });
    expect(body.results.map((r: { ok: boolean; error?: string }) => [r.ok, r.error])).toEqual([[true, undefined], [false, "stale_gate"]]);
    expect((await pipeline.get(one.id)).state).not.toBe("awaiting_approval");
    expect((await pipeline.glance(two.id)).gate?.id).toBe(moved.id);
  });

  it("a gate that changes after the list was read is the pipeline's to refuse", async () => {
    const one = await atPlan("one");
    const moving: InboxAreaDeps["pipeline"] = {
      list: () => pipeline.list(),
      glances: (ids) => pipeline.glances(ids),
      lastSeq: () => pipeline.lastSeq(),
      decide: async (...args) => {
        await pipeline.decide(one.id, "sent_back", "from another window");
        return pipeline.decide(...args);
      },
    };
    const { body } = await area({ pipeline: moving }).send("POST", "/inbox/approve-all", { split: "approve", gates: [{ taskId: one.id, gate: one.gate }] });
    expect(body.results).toMatchObject([{ ok: false, error: "stale_gate" }]);
  });
});

describe("the digest and the notices", () => {
  it("say what changed, and what is worth saying, once and over a restart", async () => {
    const first = area();
    await first.loops[0]!.start();
    const { id, gate } = await atPlan();
    bus.publish({ type: "task.deleted", id: "x", seq: 1 });
    await vi.waitFor(async () => expect((await first.get("/notices")).body.notices).toHaveLength(1));
    expect((await first.get("/notices")).body.notices).toMatchObject([{ kind: "needs_you", ref: { entity: "task", id }, seenAt: null }]);
    await first.loops[0]!.stop();

    const second = area();
    await second.loops[0]!.start();
    expect((await second.get("/notices")).body.notices, "the restart said nothing").toHaveLength(1);
    const { notices } = (await second.get("/notices")).body;
    expect((await second.get(`/notices?since=${notices[0].at}`)).body.notices).toEqual([]);
    expect((await second.get(`/notices?since=${notices[0].at}&after=${notices[0].id}`)).body.notices).toEqual([]);
    for (const path of [`/notices?after=${notices[0].id}`, `/notices?since=${notices[0].at}&after=nope`]) expect((await second.get(path)).status, path).toBe(400);
    expect(await second.send("POST", "/notices/seen", { ids: [notices[0].id] })).toMatchObject({ status: 204 });
    expect((await second.get("/notices")).body.notices[0].seenAt).not.toBeNull();

    // A poke from the bus: the new gate after a send-back is another moment.
    await pipeline.decide(id, "sent_back", "again");
    expect((await pipeline.glance(id)).gate!.id).not.toBe(gate);
    bus.publish({ type: "task.deleted", id: "x", seq: 1 });
    await vi.waitFor(async () => expect((await second.get("/notices")).body.notices).toHaveLength(2));
    await second.loops[0]!.stop();
    const rows = JSON.stringify(await db.query("select * from notices"));
    expect(rows).not.toContain("Login");

    expect((await second.get("/digest")).body).toEqual({ since: null, groups: [{ group: "needs_you", taskIds: [id] }] });
    expect(await second.send("POST", "/digest/seen", { at: new Date().toISOString() })).toMatchObject({ status: 204 });
    expect((await second.get("/digest")).body.groups).toEqual([]);
    expect((await second.get("/digest?since=2020-01-01T00:00:00Z")).body.groups).toHaveLength(1);
    for (const path of ["/digest?since=soon", "/notices?since=soon"]) expect((await second.get(path)).status, path).toBe(400);
  });
});

describe("the very first start, on a database with items that wait", () => {
  it("says none of them, over a restart too, and says the next one", async () => {
    const old = await atPlan("old");
    await pipeline.record(old.id, "jira.moved", { key: "P-1", status: "Done" });
    await db.query("update tasks set jira = $2 where id = $1", [old.id, JSON.stringify({ key: "P-1", url: "u" })]);
    const first = area({ pulls: { snapshot: { prs: [pr("ci_failed")], polledAt: "t", error: null } } });
    await first.loops[0]!.start();
    expect((await first.get("/inbox")).body.items).toHaveLength(2);
    expect((await first.get("/notices")).body.notices).toEqual([]);
    await first.loops[0]!.stop();

    const second = area({ pulls: { snapshot: { prs: [pr("ci_failed")], polledAt: "t", error: null } } });
    await second.loops[0]!.start();
    expect((await second.get("/notices")).body.notices).toEqual([]);
    const next = await atPlan("next");
    await pipeline.record(old.id, "jira.moved", { key: "P-1", status: "Blocked" });
    bus.publish({ type: "task.event", event: { id: "1", taskId: old.id, kind: "jira.moved", payload: {}, at: new Date().toISOString() } });
    await vi.waitFor(async () => expect((await second.get("/notices")).body.notices).toHaveLength(2));
    expect((await second.get("/notices")).body.notices.map((n: { kind: string; ref: { id: string } }) => [n.kind, n.ref.id])).toEqual(expect.arrayContaining([["needs_you", next.id], ["jira_moved", old.id]]));
    await second.loops[0]!.stop();
  });
});

describe("a board of 2,000 tickets", () => {
  it("a poke that changed no row reads no ticket, and one that did reads them once", async () => {
    await db.query("insert into tasks (title, description, criteria, state, retries) select 't ' || i, '', '[]'::jsonb, (array['closed','draft','pr_watch','awaiting_approval'])[1 + i % 4], '{\"verify\":0,\"e2e\":0,\"ci\":0,\"total\":0}'::jsonb from generate_series(1, 2000) i");
    await db.query("insert into approvals (task_id, kind, requested) select id, 'awaiting_approval', '{}'::jsonb from tasks where state = 'awaiting_approval'");
    const list = vi.fn(() => pipeline.list());
    const a = area({ pipeline: { list, glances: (ids) => pipeline.glances(ids), lastSeq: () => pipeline.lastSeq(), decide: (...args) => pipeline.decide(...args) } });
    const began = Date.now();
    await a.loops[0]!.start();
    expect(list).toHaveBeenCalledTimes(1);
    expect((await a.get("/inbox")).body.counts).toMatchObject({ approve: 500, all: 500 });
    for (let i = 0; i < 50; i++) {
      bus.publish({ type: "task.deleted", id: "x", seq: i });
      await a.inbox.view("machine");
    }
    expect(list, "fifty pokes, nothing changed").toHaveBeenCalledTimes(1);
    const [{ id }] = await db.query("select id from tasks where state = 'awaiting_approval' limit 1");
    await db.query("update approvals set requested = '{\"auto\": null, \"autoOff\": \"held by a person\"}' where task_id = $1", [id]);
    bus.publish({ type: "task.event", event: { id: "1", taskId: id, kind: "gate.held", payload: {}, at: new Date().toISOString() } });
    expect((await a.inbox.view("approve")).items.find((i) => i.taskId === id)!.gate!.autoOff, "a gate that changed with no write to its ticket").toBe("held by a person");
    await db.query("delete from tasks where id = $1", [id]);
    bus.publish({ type: "task.deleted", id, seq: 1 });
    expect((await a.inbox.view()).counts.approve).toBe(499);
    expect(list).toHaveBeenCalledTimes(3);
    await a.loops[0]!.stop();
    expect(Date.now() - began, "a ceiling, not a benchmark").toBeLessThan(15_000);
  }, 30_000);
});

describe("the direction", () => {
  const REPO = join(import.meta.dirname, "..", "..", "..", "..", "..", "..");
  // RFC 0016: the machine's code is three layer packages and the app. A file's key is its layer and its path inside the package.
  const TREES: Array<[layer: string, dir: string]> = [["domain", "packages/domain/src"], ["application", "packages/application/src"], ["adapters", "packages/adapters/src"], ["", "apps/machine/src"]];
  const keyed = TREES.flatMap(([layer, dir]) =>
    (readdirSync(join(REPO, dir), { recursive: true }) as string[])
      .filter((f) => f.endsWith(".ts") && !f.endsWith(".test.ts") && !f.split("/").includes("__tests__") && !f.split("/").includes("node_modules"))
      .map((f) => ({ file: join(REPO, dir, f), key: join(layer, f) })),
  );
  const files = keyed.map((k) => k.key);
  const fileOf = new Map(keyed.map((k) => [k.key, k.file]));
  /** The names a file exports with a declaration (`export class X`, `export const X`, `export type X`...). */
  const declaredIn = (key: string) => [...readFileSync(fileOf.get(key)!, "utf8").matchAll(/^export (?:abstract )?(?:declare )?(?:class|function|const|let|type|interface|enum) (\w+)/gm)].map((m) => m[1]!);
  const importsOf = (key: string) => [...readFileSync(fileOf.get(key)!, "utf8").matchAll(/import\s+(?:type\s+)?(?:\{([^}]*)\}|[^;]*?)\s+from "([^"]+)"/g)].map((m) => ({ spec: m[2]!, names: (m[1] ?? "").split(",").map((n) => n.trim().replace(/^type\s+/, "").split(/\s+as\s+/)[0]!).filter(Boolean) }));
  /** What a file imports, as keys: a relative import resolves to the file's key; an alias or a package subpath (`@domain/x`, `@hardness/domain/x`) to the feature's index. */
  const imports = (key: string) =>
    importsOf(key).flatMap(({ spec }) => {
      const pkg = /^@(?:hardness\/)?(domain|application|adapters)\/([^/]+)/.exec(spec);
      if (pkg) return [`${pkg[1]}/${pkg[2]}/index.ts`];
      return spec.startsWith(".") ? [join(key, "..", spec)] : [];
    });
  const INBOX = /^(domain\/inbox\/(inbox|inbox-notices|index)|application\/inbox\/(inbox|inbox-store|index)|adapters\/persistence\/inbox\/inbox-store|adapters\/http\/routes\/inbox\/inbox\.(routes|openapi)|bootstrap\/areas\/inbox)\.ts$/;

  it("the inbox reads others, and nothing but the list of areas depends on it", () => {
    // The two index.ts files are the feature folders' public API; the other eight are the inbox's own files (as before the move).
    const own = files.filter((f) => INBOX.test(f) && !f.endsWith("/index.ts"));
    expect(own).toHaveLength(8);
    // A feature's barrel is its public API: importing it for something else (the SLA clocks, say) is not depending on the inbox, so a barrel counts only for a name the inbox's own files declare.
    const names = new Set(own.flatMap(declaredIn));
    const dependsOnInbox = (f: string) =>
      importsOf(f).some(({ spec, names: imported }) => {
        const pkg = /^@(?:hardness\/)?(domain|application|adapters)\/([^/]+)/.exec(spec);
        if (pkg) return INBOX.test(`${pkg[1]}/${pkg[2]}/index.ts`) && imported.some((n) => names.has(n));
        return spec.startsWith(".") && INBOX.test(join(f, "..", spec));
      });
    const dependents = files.filter((f) => !INBOX.test(f) && dependsOnInbox(f));
    expect(dependents.filter((f) => f !== "bootstrap/areas/index.ts" && f !== "bootstrap/inbox.ts")).toEqual([]);
  });

  it("its rules import no port and no adapter, and its application no adapter", () => {
    for (const f of ["domain/inbox/inbox.ts", "domain/inbox/inbox-notices.ts"]) expect(imports(f).filter((i) => !i.startsWith("domain/")), f).toEqual([]);
    for (const f of ["application/inbox/inbox.ts", "application/inbox/inbox-store.ts", "application/ops/poke.ts"]) expect(imports(f).filter((i) => i.startsWith("adapters/") || i.startsWith("bootstrap/")), f).toEqual([]);
  });
});
