// Approving a split makes its child cards (wave 15, slice 5): once, in dependency order, each with the origin's repository and
// engines and nothing else. The origin ends `split`, and only the approval makes anything.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { Pipeline, SplitNotValidError } from "../pipeline.ts";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { StubStages } from "../stages/stubs.ts";
import { previewOn } from "@hardness/testing/policies";
import { freshTestDatabase } from "@hardness/testing/database";
import { cardOf, trustOf } from "@hardness/domain/shared";

let db: DataSource;
const stubs = new StubStages();
let pipeline: Pipeline;
const seen: Array<{ id: string; stage: string }> = [];

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
const runner = (stage: Parameters<StubStages["runnerFor"]>[0]) => {
  const inner = stubs.runnerFor(stage);
  return async (context: StageContext) => (seen.push({ id: context.task.id, stage }), inner(context));
};
const make = (options: Record<string, unknown> = {}) => new TestPipeline(db, runner, { inline: true, policies: previewOn, hasConfig: () => true, ...options });
beforeEach(async () => {
  await pipeline?.shutdown();
  await db.query("truncate tasks cascade");
  stubs.reset();
  seen.length = 0;
  pipeline = make();
});

const words = (n: number) => Array.from({ length: n }, (_, i) => `w${i}`).join(" ");
const part = (n: number, over: Record<string, unknown> = {}) => ({ title: `Part ${n}`, goal: words(25), acceptance_criteria: [`works ${n}`], covers: [`C${n}`], files_hint: [`src/part${n}.ts`], est_loc: 400, depends_on: [] as number[], order: n, ...over });
const gate = (children: unknown[], via: "cards" | "tickets" = "cards", extra: Record<string, unknown> = {}): StageResult => ({
  outcome: "pass",
  detail: { outcome: "split", summary: "over", split: { children, rounds: 1, judged: true, via }, size: { verdict: "over", estLoc: 4000, planned: null, limit: { target: [1000, 2000], hard: 2500 }, by: "decision" }, risk: { level: "high", machine: "high", scores: {} }, flagged: ["over the size limit"], decisions: { split_check: "rec-split" }, ...extra },
});
const origin = async (p: Pipeline = pipeline, order: Record<string, unknown> = {}) => {
  const task = await p.createTask({ title: "Everything", description: "the whole thing", criteria: ["csv", "pdf"], repoPath: "/r/app", stages: { plan: "claude:opus" } as never, ...order });
  await p.start(task.id);
  return task.id;
};
/** The approval of a high-risk origin's split: two distinct names, as a plan of that risk needs. The answer is the last one's. */
const approve = async (p: Pipeline, id: string, reason?: string) => {
  await p.decide(id, "approved", reason, undefined, { approver: "ana" });
  return p.decide(id, "approved", reason, undefined, { approver: "bo" });
};
const count = async (): Promise<number> => Number((await db.query("select count(*)::int as n from tasks"))[0].n);
const children = async (id: string) => (await db.query("select id from tasks where id <> $1 order by created_at, id", [id])).map((r: { id: string }) => r.id as string);

describe("approving a split", () => {
  it("makes the child cards once, archives the origin as split, and logs one event per child", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const id = await origin();
    expect(await count()).toBe(1);
    const done = await approve(pipeline, id, "split it");
    expect(done).toMatchObject({ state: "archived", archiveReason: "split" });
    const kids = await children(id);
    expect(kids).toHaveLength(2);
    const events = await pipeline.events(id);
    expect(events.find((e) => e.kind === "card.split")?.payload).toEqual({ children: 2, via: "cards" });
    for (const [i, kid] of kids.entries()) expect((await pipeline.events(kid)).find((e) => e.kind === "card.child")?.payload).toEqual({ of: id, n: i + 1, total: 2 });
    expect(cardOf(await pipeline.get(id)).splitInto).toEqual(kids);
    expect((await pipeline.approvals(id))[0]).toMatchObject({ decision: "approved" });
  });

  it("gives a child the origin's repository and engines, its own criteria and stack, and nothing else of the origin", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const p = make({ jiraSite: "https://acme.atlassian.net" });
    pipeline = p;
    const source = { kind: "github", repo: "o/a", number: 7, url: "https://github.com/o/a/issues/7", authorAssociation: "OWNER" } as const;
    const jira = { key: "PLAT-9", url: "https://acme.atlassian.net/browse/PLAT-9", issueType: null, status: null, priority: null, dueAt: null, syncedAt: null };
    const id = await origin(p, { source, jira, reporter: { id: "marta" }, followers: ["ana"], links: { doc: "https://example.com/d" }, attachments: [{ name: "a", url: "https://example.com/a" }] });
    await approve(p, id);
    const [first, second] = await children(id);
    const a = await p.get(first!);
    const b = await p.get(second!);
    expect(a).toMatchObject({ title: "Part 1", repoPath: "/r/app", stages: { plan: "claude:opus" }, criteria: ["works 1"], source: null, jira: null, record: null, evidence: null, classification: null });
    expect(a.description).toContain(`Part 1 of 2 of card ${id.slice(0, 8)}.`);
    expect(a.description).toContain("src/part1.ts");
    const ca = cardOf(a);
    expect(ca).toMatchObject({ sources: [], reporter: null, followers: [], links: {}, attachments: [], originMachine: "automation", splitFrom: id, splitPart: { n: 1, of: 2 }, riskFloor: "high", startWhenReady: true, dedup: { chosen: "neither", outcome: "none" } });
    expect(ca.hints).toMatchObject({ size: expect.any(String) });
    expect(ca.dependsOn).toBeUndefined();
    expect(cardOf(b)).toMatchObject({ dependsOn: [first], splitPart: { n: 2, of: 2 } });
    expect(await p.approvals(first!)).toEqual([expect.objectContaining({ decision: null })]);
  });

  it("tells each child the whole split: which part is its own, which are done before it and which are not its work", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] }), part(3, { depends_on: [2], covers: [] }), part(4, { covers: [] })]));
    const id = await origin();
    await approve(pipeline, id);
    const third = await pipeline.get((await children(id))[2]!);
    expect(third.description).toContain(
      ["The whole change, split into parts. Build only part 3.", "1. Part 1 (done before yours)", "2. Part 2 (done before yours)", "3. Part 3 (yours)", "4. Part 4 (not yours)"].join("\n"),
    );
  });

  it("puts each part of a split across repositories in its own repository's checkout; a part with no checkout stays a draft that says to clone it", async () => {
    const g = gate([part(1, { repo: "acme/backend" }), part(2, { depends_on: [1], repo: "acme/app" }), part(3, { covers: [], repo: "acme/infra" })]);
    (g.detail!.split as Record<string, unknown>).repos = [{ slug: "acme/app", path: "/r/app" }, { slug: "acme/backend", path: "/r/backend" }, { slug: "acme/infra", path: null }];
    stubs.plan("test_design", g);
    const id = await origin();
    await approve(pipeline, id);
    const [backend, app, infra] = await Promise.all((await children(id)).map((k: string) => pipeline.get(k)));
    expect(backend).toMatchObject({ repoPath: "/r/backend", jira: null });
    expect(app).toMatchObject({ repoPath: "/r/app" });
    expect(cardOf(app!)).toMatchObject({ dependsOn: [backend!.id] });
    expect(infra).toMatchObject({ repoPath: null, state: "draft" });
    expect(infra!.description).toContain("clone acme/infra");
  });

  it("puts a part the decomposer left without a repository where its files are, else in this card's own (GATHERAPP-4)", async () => {
    const g = gate([part(1, { files_hint: ["backend/routes/cases.py"] }), part(2, { depends_on: [1], files_hint: ["src/records-view.ts"] })]);
    (g.detail!.split as Record<string, unknown>).repos = [{ slug: "acme/backend", path: "/r/backend" }, { slug: "acme/app", path: "/r/app" }];
    stubs.plan("test_design", g);
    const id = await origin();
    await approve(pipeline, id);
    const [backend, app] = await Promise.all((await children(id)).map((k: string) => pipeline.get(k)));
    expect(backend).toMatchObject({ repoPath: "/r/backend" });
    expect(app).toMatchObject({ repoPath: "/r/app" });
  });

  it("refuses a part that names a repository the gate did not list", async () => {
    const g = gate([part(1, { repo: "acme/backend" }), part(2, { repo: "evil/other" })]);
    (g.detail!.split as Record<string, unknown>).repos = [{ slug: "acme/backend", path: "/r/backend" }];
    stubs.plan("test_design", g);
    const id = await origin();
    await expect(approve(pipeline, id)).rejects.toBeInstanceOf(SplitNotValidError);
  });

  it("makes the child cards of an untrusted card that nobody released untrusted too, with no ticket of their own", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const source = { kind: "github", repo: "o/a", number: 7, url: "https://github.com/o/a/issues/7", authorAssociation: "NONE" } as const;
    const id = await origin(pipeline, { source });
    expect(trustOf(await pipeline.get(id))).toBe("untrusted");
    await approve(pipeline, id);
    const kids = await children(id);
    expect(kids).toHaveLength(2);
    for (const kid of kids) {
      const child = await pipeline.get(kid);
      expect(child.source).toEqual({ kind: "luna", by: "person", untrustedOrigin: true });
      expect(trustOf(child)).toBe("untrusted");
    }
  });

  it("refuses to approve the split of a card whose source is held now, and makes no child", async () => {
    const state = { held: false };
    const p = make({ sourceHeld: async () => state.held });
    pipeline = p;
    stubs.plan("test_design", gate([part(1), part(2)]));
    const source = { kind: "jira", key: "PAY-1", url: "https://x/PAY-1", issueType: null } as const;
    const id = await origin(p, { source });
    state.held = true;
    await expect(approve(p, id)).rejects.toMatchObject({ name: "HeldSafetyError" });
    expect(await count()).toBe(1);
    expect((await p.get(id)).state).toBe("awaiting_approval");
    state.held = false;
    // The first name is kept from the first try: the second name is what is left to give.
    expect(await p.decide(id, "approved", undefined, undefined, { approver: "bo" })).toMatchObject({ archiveReason: "split" });
  });

  it("makes the child cards of a released ticket's card run untrusted, and those of an ordinary card trusted", async () => {
    for (const released of [true, false]) {
      await db.query("truncate tasks cascade");
      stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
      const p = make({ sourceReleased: async () => released });
      pipeline = p;
      const source = { kind: "github", repo: "o/a", number: 7, url: "https://github.com/o/a/issues/7", authorAssociation: "OWNER" } as const;
      const id = await origin(p, { source });
      expect(trustOf(await p.get(id))).toBe(released ? "untrusted" : "trusted");
      await approve(p, id);
      const kids = await children(id);
      expect(kids).toHaveLength(2);
      for (const kid of kids) expect(trustOf(await p.get(kid))).toBe(released ? "untrusted" : "trusted");
      await p.shutdown();
    }
  });

  it("never lets a child's own title link a Jira issue", async () => {
    stubs.plan("test_design", gate([part(1, { title: "PLAT-123 do part one" }), part(2, { depends_on: [1] })]));
    const p = make({ jiraSite: "https://acme.atlassian.net" });
    pipeline = p;
    const id = await origin(p);
    await approve(p, id);
    for (const kid of await children(id)) expect((await p.get(kid)).jira).toBeNull();
  });

  it("starts the children with no dependency and leaves the others as drafts waiting to be ready", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const id = await origin();
    seen.length = 0;
    await approve(pipeline, id);
    const [first, second] = await children(id);
    expect((await pipeline.get(first!)).state).toBe("awaiting_approval");
    expect((await pipeline.get(second!)).state).toBe("draft");
    expect(seen.some((s) => s.id === second)).toBe(false);
  });

  it("builds the branch of a part from ids when its workspace is made", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const id = await origin();
    await approve(pipeline, id);
    const { workspaceFor } = await import("@hardness/testing/adapters/git");
    const [first] = await children(id);
    expect(workspaceFor(await pipeline.get(first!), "/r/app", "/w").branch).toBe(`task/${first!.slice(0, 8)}-part-1-of-${id.slice(0, 8)}`);
  });

  it("makes no second card on a retry: a failure midway leaves the gate open and the next approval goes on from the keys", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const id = await origin();
    const real = pipeline.createTaskOnce.bind(pipeline);
    let calls = 0;
    const spy = vi.spyOn(pipeline, "createTaskOnce").mockImplementation(async (order, key) => {
      calls += 1;
      if (calls === 2) throw new Error("the database blinked");
      return real(order, key);
    });
    await expect(approve(pipeline, id)).rejects.toThrow("blinked");
    expect((await pipeline.get(id)).state).toBe("awaiting_approval");
    expect((await pipeline.approvals(id))[0]!.decision).toBeNull();
    expect(await count()).toBe(2);
    spy.mockRestore();
    await pipeline.decide(id, "approved", undefined, undefined, { approver: "bo" });
    expect(await count()).toBe(3);
    expect((await pipeline.get(id)).archiveReason).toBe("split");
  });

  it("refuses a split the repository's limits would not pass now", async () => {
    stubs.plan("test_design", gate([part(1, { covers: [] }), part(2)]));
    const id = await origin();
    await expect(approve(pipeline, id)).rejects.toBeInstanceOf(SplitNotValidError);
    expect(await count()).toBe(1);
  });

  it("is refused with split_changed when the gate's way of splitting is not what the approval would do now", async () => {
    stubs.plan("test_design", gate([part(1), part(2)], "tickets"));
    const id = await origin();
    await expect(approve(pipeline, id)).rejects.toMatchObject({ name: "SplitChangedError" });
    expect(await count()).toBe(1);
    await pipeline.shutdown();
    await db.query("truncate tasks cascade");
    const create = vi.fn();
    pipeline = make({ splitTickets: { knows: async () => ({ tool: "jira", key: "PLAT-1" }), create } });
    stubs.plan("test_design", gate([part(1), part(2)], "cards"));
    const again = await origin();
    await expect(approve(pipeline, again)).rejects.toMatchObject({ name: "SplitChangedError" });
    expect(create).not.toHaveBeenCalled();
  });

  it("with the gate opened for tickets, creates the tickets through the port in place of cards and archives the origin", async () => {
    const create = vi.fn(async () => ({ keys: ["PLAT-2", "PLAT-3"] }));
    pipeline = make({ splitTickets: { knows: async () => ({ tool: "jira", key: "PLAT-1" }), create } });
    stubs.plan("test_design", gate([part(1), part(2)], "tickets"));
    const id = await origin();
    const done = await approve(pipeline, id);
    expect(done).toMatchObject({ state: "archived", archiveReason: "split" });
    expect(create).toHaveBeenCalledTimes(1);
    // The gate's own id and the origin's risk level go with the children: a child ticket keeps the floor.
    expect(create).toHaveBeenCalledWith(expect.anything(), expect.any(Array), expect.any(String), expect.stringMatching(/^(low|medium|high)$/));
    expect(await count()).toBe(1);
    expect((await pipeline.events(id)).find((e) => e.kind === "card.split")?.payload).toEqual({ children: 2, via: "tickets" });
  });

  it("opens the gate with the way it would split now: tickets when the card's source is a ticket the port knows, cards otherwise", async () => {
    pipeline = make({ splitTickets: { knows: async () => ({ tool: "jira", key: "PLAT-1" }), create: async () => ({ keys: [] }) } });
    expect(await pipeline.splitVia(await pipeline.createTask({ title: "t" }))).toBe("tickets");
    expect(await make().splitVia(await pipeline.createTask({ title: "t" }))).toBe("cards");
  });

  it("does not let wave 14's duplicate check merge two parts of one split", async () => {
    const decide = vi.fn(async () => ({ answer: { related: { choice: "slot1", confidence: 0.99 }, same: { value: true, p: 0.99 } } as never }));
    pipeline = make({ dedup: { decide: decide as never } });
    stubs.plan("test_design", gate([part(1), part(2)]));
    const id = await origin();
    decide.mockClear();
    await approve(pipeline, id);
    expect(decide).not.toHaveBeenCalled();
    for (const kid of await children(id)) expect((await pipeline.get(kid)).state).not.toBe("archived");
  });
});

describe("children are keyed by gate (wave 15 security pass)", () => {
  it("a partial approval that left a child, a send-back, a new proposal and an approval that succeeds: the leftover is archived and never started, the new gate makes its own set", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const id = await origin();
    const real = pipeline.createTaskOnce.bind(pipeline);
    let calls = 0;
    const spy = vi.spyOn(pipeline, "createTaskOnce").mockImplementation(async (order, key) => {
      calls += 1;
      if (calls === 2) throw new Error("the database blinked");
      return real(order, key);
    });
    await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" });
    await expect(pipeline.decide(id, "approved", undefined, undefined, { approver: "bo" })).rejects.toThrow("blinked");
    spy.mockRestore();
    const [leftover] = await children(id);
    expect(leftover).toBeDefined();
    stubs.plan("test_design", gate([part(1), part(2)]));
    await pipeline.decide(id, "changes_requested", "split it differently");
    expect((await pipeline.get(id)).state).toBe("awaiting_approval");
    expect((await pipeline.get(leftover!)).state).toBe("archived");
    expect(seen.filter((x) => x.id === leftover)).toEqual([]);
    expect((await pipeline.events(leftover!)).some((e) => e.kind === "card.child")).toBe(true);
    await approve(pipeline, id);
    const made = (await children(id)).filter((c: string) => c !== leftover);
    expect(made).toHaveLength(2);
    expect((await pipeline.get(id)).archiveReason).toBe("split");
    expect((await pipeline.get(leftover!)).state).toBe("archived");
    expect((await pipeline.get(id)).card?.splitInto).toEqual(made);
  });

  it("a rejected split gate archives the children it left behind", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const id = await origin();
    const real = pipeline.createTaskOnce.bind(pipeline);
    let calls = 0;
    const spy = vi.spyOn(pipeline, "createTaskOnce").mockImplementation(async (order, key) => {
      calls += 1;
      if (calls === 2) throw new Error("the database blinked");
      return real(order, key);
    });
    await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" });
    await expect(pipeline.decide(id, "approved", undefined, undefined, { approver: "bo" })).rejects.toThrow("blinked");
    spy.mockRestore();
    const [leftover] = await children(id);
    await pipeline.decide(id, "rejected", "no");
    expect((await pipeline.get(leftover!)).state).toBe("archived");
  });
});

describe("an automatic approval at a split gate (wave 15 security pass)", () => {
  it("is refused by decideNow itself, whatever called it: no child is made and the gate stays open", async () => {
    stubs.plan("test_design", gate([part(1), part(2)]));
    const id = await origin();
    await expect(pipeline.decide(id, "approved", undefined, undefined, { auto: true })).rejects.toMatchObject({ name: "SplitAutoApprovalError" });
    expect(await count()).toBe(1);
    expect((await pipeline.get(id)).state).toBe("awaiting_approval");
  });
});

describe("a child inherits its origin's audience (wave 15 security pass)", () => {
  it("sees no more closed cards than a stranger's Jira-born origin, though the child has no source of its own and posts nowhere", async () => {
    stubs.plan("test_design", gate([part(1), part(2)]));
    const jira = { kind: "jira", key: "PAY-1", url: "https://x/PAY-1", issueType: null } as never;
    const id = await origin(pipeline, { source: jira });
    const plain = await pipeline.createTask({ title: "Typed in the TUI", description: "t", repoPath: "/r/app" });
    await db.query("update tasks set state = 'closed', state_since = now(), diff_added = 10, diff_removed = 1 where id = $1", [plain.id]);
    const before = (await pipeline.closedSized(await pipeline.get(id))).map((c) => c.id);
    expect(before).not.toContain(plain.id);
    await approve(pipeline, id);
    const child = await pipeline.get((await pipeline.get(id)).card!.splitInto![0]!);
    expect(child.source).toBeNull();
    expect((await pipeline.closedSized(child)).map((c) => c.id)).toEqual(before);
  });
});

describe("what an approved split teaches split_check", () => {
  it("confirms the record: every answer stands", async () => {
    const learned: Array<Record<string, unknown>> = [];
    const yes = { covers: { value: true, p: 0.9 }, no_overlap: { value: true, p: 0.9 }, stand_alone: { value: true, p: 0.9 } };
    pipeline = make({ truth: { learned: async (f: Record<string, unknown>) => (learned.push(f), true), answerOf: async () => yes } });
    stubs.plan("test_design", gate([part(1), part(2)]));
    const id = await origin();
    await approve(pipeline, id);
    expect(learned.filter((l) => l.pack === "split_check")).toEqual([expect.objectContaining({ recordId: "rec-split", source: "split_approved", label: { covers: { value: true }, no_overlap: { value: true }, stand_alone: { value: true } } })]);
  });
});

describe("who may approve a split", () => {
  const low = { risk: { level: "low", machine: "low", scores: {} } };
  it("needs the approvers a plan of the origin's risk needs: one name makes nothing, the second distinct name makes the children", async () => {
    stubs.plan("test_design", gate([part(1), part(2)]));
    const id = await origin();
    const first = await pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" });
    expect(first.state).toBe("awaiting_approval");
    expect(await count()).toBe(1);
    expect((await pipeline.events(id)).find((e) => e.kind === "approval.partial")?.payload).toMatchObject({ approver: "ana", needed: 2, have: 1 });
    await expect(pipeline.decide(id, "approved", undefined, undefined, { approver: "ana" })).rejects.toMatchObject({ name: "SameApproverError" });
    expect(await count()).toBe(1);
    expect(await pipeline.decide(id, "approved", undefined, undefined, { approver: "bo" })).toMatchObject({ state: "archived", archiveReason: "split" });
    expect(await count()).toBe(3);
  });

  it("asks for a name at all when the rule needs two", async () => {
    stubs.plan("test_design", gate([part(1), part(2)]));
    const id = await origin();
    await expect(pipeline.decide(id, "approved")).rejects.toMatchObject({ name: "ApproverRequiredError" });
    expect(await count()).toBe(1);
  });

  it("needs the same approvers to keep a high-risk card whole", async () => {
    stubs.plan("test_design", gate([part(1), part(2)]));
    const id = await origin();
    const one = await pipeline.decide(id, "approved", "keep it", { keepWhole: true }, { approver: "ana" });
    expect(one.state).toBe("awaiting_approval");
    expect((await pipeline.approvals(id)).every((a) => a.decision === null)).toBe(true);
    const done = await pipeline.decide(id, "approved", "keep it", { keepWhole: true }, { approver: "bo" });
    expect(done.id).toBe(id);
    expect((await pipeline.approvals(id))[0]).toMatchObject({ decision: "approved", response: { keepWhole: true } });
  });

  it("records every approver's name when a high-risk card is kept whole", async () => {
    stubs.plan("test_design", gate([part(1), part(2)]));
    const id = await origin();
    await pipeline.decide(id, "approved", "keep it", { keepWhole: true }, { approver: "ana" });
    await pipeline.decide(id, "approved", "keep it", { keepWhole: true }, { approver: "bo" });
    expect((await pipeline.approvals(id))[0]).toMatchObject({ response: { keepWhole: true, approver: "bo", approvers: ["ana", "bo"] } });
  });

  it("keeps one tap for an origin that is not high risk", async () => {
    stubs.plan("test_design", gate([part(1), part(2)], "cards", low));
    const id = await origin();
    expect(await pipeline.decide(id, "approved")).toMatchObject({ archiveReason: "split" });
    expect(await count()).toBe(3);
  });
});

describe("a part that depends on a part in another repository", () => {
  it("sees that part's open PR, its plan and its diff; a dependency in its own repository, or with no PR, adds nothing", async () => {
    const { PgTaskStore } = await import("@hardness/testing/adapters/persistence");
    const store = new PgTaskStore(db);
    const asked: Array<[string, number]> = [];
    const p = make({ dependencyDiff: async (repoPath: string, n: number) => (asked.push([repoPath, n]), "+export const route = '/api/x';") });
    pipeline = p;
    const backend = await p.createTask({ title: "API", description: "the backend part", criteria: ["api"], repoPath: "/r/backend" });
    const same = await p.createTask({ title: "Same repo", description: "x", criteria: ["x"], repoPath: "/r/app" });
    const app = await p.createTask({ title: "Screen", description: "the app part", criteria: ["screen"], repoPath: "/r/app", stack: { dependsOn: [backend.id, same.id] } } as never);
    expect(await p.dependencyChanges(app.id)).toEqual([]);
    await store.recordEvent({ taskId: backend.id, kind: "stage.pr.opened", payload: { url: "https://github.com/acme/backend/pull/12", number: 12 }, stageRunId: null });
    await store.recordEvent({ taskId: same.id, kind: "stage.pr.opened", payload: { url: "https://github.com/acme/app/pull/3", number: 3 }, stageRunId: null });
    expect(await p.dependencyChanges(app.id)).toEqual([{ repo: "/r/backend", pr: "https://github.com/acme/backend/pull/12", summary: "API\n\nthe backend part", diff: "+export const route = '/api/x';" }]);
    expect(asked).toEqual([["/r/backend", 12]]);
  });
});

describe("the parts of a ticket across repositories, for a part's PR", () => {
  it("are its position, the origin's Jira key and the other parts' open PRs; a split inside one repository has none", async () => {
    const { PgTaskStore } = await import("@hardness/testing/adapters/persistence");
    const store = new PgTaskStore(db);
    const g = gate([part(1, { repo: "acme/backend" }), part(2, { depends_on: [1], repo: "acme/app" })]);
    (g.detail!.split as Record<string, unknown>).repos = [{ slug: "acme/app", path: "/r/app" }, { slug: "acme/backend", path: "/r/backend" }];
    stubs.plan("test_design", g);
    const jira = { key: "ORCH-12", url: "https://acme.atlassian.net/browse/ORCH-12", issueType: null, status: null, priority: null, dueAt: null, syncedAt: null };
    const p = make({ jiraSite: "https://acme.atlassian.net" });
    pipeline = p;
    const id = await origin(p, { jira });
    await approve(p, id);
    const [backend, app] = await children(id);
    expect(await p.partsOf(app!)).toEqual({ n: 2, of: 2, ticket: "ORCH-12", others: [] });
    await store.recordEvent({ taskId: backend!, kind: "stage.pr.opened", payload: { url: "https://github.com/acme/backend/pull/4", number: 4 }, stageRunId: null });
    expect(await p.partsOf(app!)).toEqual({ n: 2, of: 2, ticket: "ORCH-12", others: [{ repo: "/r/backend", pr: "https://github.com/acme/backend/pull/4" }] });
  });

  it("are none for a card that is no part, or a part of a split inside one repository", async () => {
    stubs.plan("test_design", gate([part(1), part(2, { depends_on: [1] })]));
    const id = await origin();
    await approve(pipeline, id);
    const [first] = await children(id);
    expect(await pipeline.partsOf(first!)).toBeUndefined();
    expect(await pipeline.partsOf(id)).toBeUndefined();
  });
});
