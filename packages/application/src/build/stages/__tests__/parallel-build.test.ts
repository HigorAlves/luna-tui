// The parallel phase of Build (RFC 0014), with every dependency a fake: no Docker, no git, no Postgres. The git part is in parallel-build.git.test.ts.
import { groupsOf, independent, remaining } from "@hardness/domain/planning";
import type { Ledger, Slice } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { foldLanded, landedOutOfMap } from "@hardness/domain/build";
import { resumeLedger } from "@hardness/domain/build";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { type ParallelBuildDeps, type StepGroupLike, MAX_WRITERS, everTwoReady, withWriters, writerRoom } from "../parallel-build.ts";

const hex = (c: string) => c.repeat(40);
const TIP = hex("0");
const CARD = "/cards/card";

const slice = (n: number): Slice => ({ title: `Step ${n}`, est_loc: 10, touchpoints: [`src/${n}.ts`], acceptance: [`step ${n} works`] });
/** A stub of the grouping (lane `groups` owns the real one): the groups a test names, by step. */
const groupingOf = (groups: number[][], needs: Record<number, number[]> = {}) => {
  const all: StepGroupLike[] = groups.map((steps) => ({ steps, files: steps.map((n) => `src/${n}.ts`), estLoc: steps.length * 10, needs: needs[steps[0]!] ?? [] }));
  return {
    groupsOf: () => all,
    remaining: (gs: StepGroupLike[], done: ReadonlySet<number>) => gs.filter((g) => g.steps.some((s) => !done.has(s))),
    independent: (gs: StepGroupLike[], n: number, done: ReadonlySet<number>) => gs.filter((g) => g.needs.every((s) => done.has(s))).slice(0, n),
  };
};

type Writer = { steps: number[]; context: StageContext; extra: Parameters<ParallelBuildDeps["runWriter"]>[1] };
type Answer = (w: Writer) => Promise<StageResult> | StageResult;
const passed = (steps: number[], more: Partial<StageResult> = {}, committed: readonly number[] = steps): StageResult => ({
  outcome: "pass",
  usage: { turns: 2, costUsd: 1, tokens: { input: 10, output: 5 } },
  detail: { ledger: { schema: 1, slices: steps.map((id) => ({ id, title: `Step ${id}`, status: committed.includes(id) ? "committed" : "green", commit: committed.includes(id) ? own(id) : null, actualLoc: 7 })) } },
  ...more,
});
/** A writer's own commit for a step, and the commit the machine makes of it. */
const own = (step: number) => hex(String.fromCharCode(96 + step));
const pickedOf = (sha: string) => hex(String(sha.charCodeAt(0) - 96));

interface Setup {
  groups?: number[][];
  /** What a group needs done first, by its first step. */
  needs?: Record<number, number[]>;
  steps?: number;
  writers?: number;
  min?: number;
  answer?: Answer;
  over?: (deps: ParallelBuildDeps) => Partial<ParallelBuildDeps>;
  ledger?: Ledger | null;
  context?: Partial<StageContext>;
  extra?: Parameters<ReturnType<typeof withWriters>>[1];
  ordinary?: (context: StageContext) => StageResult;
}

async function run(o: Setup = {}) {
  const steps = o.steps ?? 8;
  const groups = o.groups ?? [[1, 2, 3, 4], [5, 6, 7, 8]];
  const slices = Array.from({ length: steps }, (_, i) => slice(i + 1));
  const events: Array<{ kind: string; payload: Record<string, any> }> = [];
  const log: string[] = [];
  const writers: Writer[] = [];
  const ordinary: StageContext[] = [];
  const extras: unknown[] = [];
  let tip = TIP;
  let live = 0;
  let most = 0;
  const base: ParallelBuildDeps = {
    settings: async () => ({ writers: o.writers ?? 2, parallelMinSteps: o.min ?? 8 }),
    grouping: groupingOf(groups, o.needs),
    ledger: async () => o.ledger ?? null,
    identity: async () => ({ name: "n", email: "e" }),
    runWriter: async (context, extra) => {
      const w = { steps: extra.writer.steps, context, extra };
      writers.push(w);
      live += 1;
      most = Math.max(most, live);
      try {
        return await (o.answer ?? ((x) => passed(x.steps)))(w);
      } finally {
        live -= 1;
      }
    },
    workspaces: {
      make: async (_card, _base, _task, first, attempt) => (log.push(`make ${first}`), { path: `${CARD}.helper-${first}-${attempt}`, branch: `luna-helper-${first}`, ref: `refs/${first}` }),
      remove: async (path) => void log.push(`remove ${path}`),
    },
    git: {
      tip: async () => tip,
      dirty: async () => [],
      isAncestor: async () => true,
      takeHelperCommits: async (_card, _path, _task, first) => {
        const w = writers.find((x) => x.steps[0] === first)!;
        return { ok: true, tip: own(w.steps.at(-1)!), commits: w.steps.map(own) };
      },
      pickOnto: async (_card, onto, commits) => (log.push(`pick ${commits.length} onto ${onto[0]}`), { ok: true, picked: commits.map(pickedOf), tip: pickedOf(commits.at(-1)!) }),
      landPicked: async (_card, _branch, from, to) => (log.push(`advance ${from[0]} ${to[0]}`), (tip = to), { ok: true }),
      settleLanding: async () => {},
      dropHelperRefs: async (_card, _task, first) => void log.push(`refs ${first}`),
    },
  };
  const deps = { ...base, ...(o.over?.(base) ?? {}) };
  const context = {
    task: { id: "11111111-2222-3333-4444-555555555555", repoPath: "/repo", route: "feature", worktreePath: CARD, branch: "task/card", title: "t", description: "" },
    stage: "implementing",
    attempt: 1,
    runId: "run-1",
    approvals: [{ kind: "awaiting_approval", decision: "approved", requested: { brief: "b", criteria: [], assumptions: [], slices } }],
    priorFindings: [{ title: "x" }],
    signal: new AbortController().signal,
    started: async () => {},
    emit: async (kind: string, payload: Record<string, any>) => void events.push({ kind, payload }),
    ...o.context,
  } as unknown as StageContext;
  const result = await withWriters(async (ctx, given) => (ordinary.push(ctx), extras.push(given), (o.ordinary ?? (() => ({ outcome: "pass", usage: { turns: 3, costUsd: 2, tokens: { input: 1, output: 1 } }, detail: {} })))(ctx) as StageResult), deps)(context, o.extra ?? {});
  const of = (state: string) => events.filter((e) => e.kind === "build.writer" && e.payload.state === state).map((e) => e.payload);
  const phase = events.filter((e) => e.kind === "build.phase").map((e) => e.payload);
  const resumed = resumeLedger({ planned: slices, previous: foldLanded(o.ledger ?? null, events.filter((e) => e.kind === "build.writer").map((e) => e.payload)), reachable: () => true });
  return { result, events, log, writers, ordinary, extras, of, phase, resumed, most, tip: () => tip };
}

const removed = (log: string[]) => log.filter((l) => l.startsWith("remove"));
const committed = (ledger: Ledger | null) => (ledger?.slices ?? []).filter((s) => s.status === "committed").map((s) => s.id);

describe("the parallel phase: what it builds", () => {
  it("builds two groups at once, lands both one after the other on the moving tip, and the ordinary run resumes past them", async () => {
    let both!: () => void;
    const together = new Promise<void>((r) => (both = r));
    let n = 0;
    const r = await run({ answer: async (w) => (++n === 2 && both(), await together, passed(w.steps)) });
    expect(r.most).toBe(2);
    expect(r.writers.map((w) => w.steps)).toEqual([[1, 2, 3, 4], [5, 6, 7, 8]]);
    expect(r.of("started").map((p) => p.steps)).toEqual([[1, 2, 3, 4], [5, 6, 7, 8]]);
    expect(r.of("landed")).toHaveLength(2);
    expect(r.log.filter((l) => l.startsWith("advance"))).toEqual(["advance 0 4", "advance 4 8"]);
    expect(r.log.filter((l) => l.startsWith("pick"))).toEqual(["pick 4 onto 0", "pick 4 onto 4"]);
    expect(committed(r.resumed)).toEqual([1, 2, 3, 4, 5, 6, 7, 8]);
    expect(r.resumed!.slices[2]!.commit).toBe(pickedOf(own(3)));
    expect(r.ordinary).toHaveLength(1);
    expect(removed(r.log)).toEqual([`remove ${CARD}.helper-1-1`, `remove ${CARD}.helper-5-1`]);
    expect(r.phase.map((p) => p.state)).toEqual(["start", "end"]);
    expect(r.phase[0]).toMatchObject({ groups: 2, writers: 2, steps: 8 });
    expect(r.phase[1]).toMatchObject({ landed: 2, dropped: 0 });
    expect(r.result.detail?.writers).toMatchObject({ landed: 2, dropped: 0, steps: 8 });
  });

  it("tells each writer its steps, the others' files and a ledger of its steps alone, under its own run, with no say over the stage's record", async () => {
    const r = await run({ extra: { testsFiles: ["src/a.test.ts"], scenarioTests: [{ scenario: "S1", file: "src/a.test.ts" }], scopeBase: hex("9") } });
    const [first, second] = r.writers;
    expect(first!.context.runId).toBe("run-1-writer-1");
    expect(second!.context.runId).toBe("run-1-writer-5");
    expect(first!.context.started).toBeUndefined();
    expect(first!.context.priorFindings).toEqual([]);
    expect(first!.extra.writer.locked).toEqual(["src/5.ts", "src/6.ts", "src/7.ts", "src/8.ts"]);
    expect(first!.extra.writer.ledger.slices.map((s) => [s.id, s.status])).toEqual([[1, "pending"], [2, "pending"], [3, "pending"], [4, "pending"]]);
    expect(first!.extra).toMatchObject({ workspace: { path: `${CARD}.helper-1-1`, branch: "luna-helper-1" }, testsFiles: ["src/a.test.ts"], scenarioTests: [{ scenario: "S1", file: "src/a.test.ts" }] });
    expect("scopeBase" in first!.extra).toBe(false);
  });

  it("starts the next group from the new tip when there are more groups than writers", async () => {
    const bases: string[] = [];
    const r = await run({ groups: [[1, 2], [3, 4], [5, 6, 7, 8]], over: (d) => ({ workspaces: { ...d.workspaces, make: async (c, base, t, s, a) => (bases.push(base[0]!), d.workspaces.make(c, base, t, s, a)) } }), answer: async (w) => (await new Promise((d) => setTimeout(d, 5 * w.steps[0]!)), passed(w.steps)) });
    expect(r.writers).toHaveLength(3);
    expect(r.most).toBe(2);
    expect(bases.slice(0, 2)).toEqual(["0", "0"]);
    expect(bases[2]).not.toBe("0");
    expect(r.of("landed")).toHaveLength(3);
  });

  it("builds only the steps not done, and leaves a done group alone", async () => {
    const ledger: Ledger = { schema: 1, slices: [1, 2].map((id) => ({ id, title: `Step ${id}`, status: "committed" as const, commit: hex("d") })) };
    const r = await run({ ledger, groups: [[1], [2, 3, 4], [5, 6, 7, 8]], min: 6 });
    expect(r.writers.map((w) => w.steps)).toEqual([[3, 4], [5, 6, 7, 8]]);
    expect(r.writers[0]!.extra.writer.locked).toEqual(["src/1.ts", "src/5.ts", "src/6.ts", "src/7.ts", "src/8.ts"]);
    expect(committed(r.resumed)).toEqual([1, 2, 3, 4, 5, 6, 7, 8]);
  });

  it("records only the steps whose commit it took: a step left without one stays undone for the ordinary run", async () => {
    const r = await run({ answer: (w) => passed(w.steps, {}, w.steps.filter((s) => s !== 2)) });
    expect(committed(r.resumed)).toEqual([1, 3, 4, 5, 6, 7, 8]);
  });

  it("hands the ordinary run what a landed writer declared outside the plan", async () => {
    const r = await run({ answer: (w) => passed(w.steps, w.steps[0] === 1 ? { detail: { ...passed(w.steps).detail, answer: { outOfMap: [{ path: "src/extra.ts", reason: "needed" }] } } } : {}), context: { acceptedOutOfMap: ["old.ts"] } });
    expect(r.ordinary[0]!.acceptedOutOfMap).toEqual(["old.ts", "src/extra.ts"]);
    expect(r.of("landed").flatMap(landedOutOfMap)).toEqual(["src/extra.ts"]);
  });

  it("measures a card with no tests commit from before the writers, in this run and on the machine's record; a tests commit stands", async () => {
    const started: unknown[] = [];
    const r = await run({ context: { started: async (f) => void started.push(f) } });
    expect(r.extras).toEqual([{ scopeBase: TIP }]);
    expect(started).toEqual([expect.objectContaining({ inputCommit: TIP })]);
    started.length = 0;
    const tests = await run({ extra: { scopeBase: hex("9") }, context: { started: async (f) => void started.push(f) } });
    expect(tests.extras).toEqual([{ scopeBase: hex("9") }]);
    expect(started).toEqual([]);
    expect((await run({ context: { firstInputCommit: hex("7") } })).extras).toEqual([{}]);
    expect((await run({ context: { attempt: 2 } })).extras).toEqual([{}]);
  });

  it("shows the branch after each landing, and a failure to is only a note", async () => {
    const shown: string[] = [];
    const r = await run({ over: () => ({ landed: async (_c, to) => (shown.push(to[0]!), Promise.reject(new Error("offline"))) }) });
    expect(shown).toEqual(["4", "8"]);
    expect(r.of("landed")).toHaveLength(2);
  });
});

describe("the parallel phase: what it drops", () => {
  const conflictOn = (first: number): Setup["over"] => (d) => ({ git: { ...d.git, pickOnto: async (c, onto, commits, i, t, target) => (target.slice === first ? { ok: false, conflict: true, files: ["src/shared.ts"] } : d.git.pickOnto(c, onto, commits, i, t, target)) } });

  it("drops a writer whose commits conflict, says why, and leaves its steps undone", async () => {
    const r = await run({ over: conflictOn(5) });
    expect(r.of("dropped")).toEqual([expect.objectContaining({ steps: [5, 6, 7, 8], why: "conflict", files: ["src/shared.ts"] })]);
    expect(committed(r.resumed)).toEqual([1, 2, 3, 4]);
    expect(r.log.filter((l) => l.startsWith("advance"))).toEqual(["advance 0 4"]);
    expect(removed(r.log)).toHaveLength(2);
    expect(r.result.outcome).toBe("pass");
  });

  it("drops a writer that touched a locked file or a scenario test it may not change, and takes with those locks and the group's cap", async () => {
    const asked: Array<Record<string, unknown>> = [];
    const r = await run({
      extra: { testsFiles: ["src/a.test.ts", "src/unlocked.test.ts"] },
      context: { unlockedTests: ["src/unlocked.test.ts"] },
      over: (d) => ({ git: { ...d.git, takeHelperCommits: async (c, p, t, s, b, options) => (asked.push({ ...options }), s === 1 ? { ok: false, reason: "locked_file", detail: "touches 1 file", files: ["src/5.ts"] } : d.git.takeHelperCommits(c, p, t, s, b, options)) } }),
    });
    expect(asked[0]).toMatchObject({ locked: ["src/5.ts", "src/6.ts", "src/7.ts", "src/8.ts", "src/a.test.ts"], maxCommits: 60 });
    expect(r.of("dropped")).toEqual([expect.objectContaining({ steps: [1, 2, 3, 4], why: "locked_file", files: ["src/5.ts"] })]);
    expect(committed(r.resumed)).toEqual([5, 6, 7, 8]);
  });

  it.each([
    ["escalates", { outcome: "escalated", detail: { reason: "stuck", escalation: "other" } }, "escalated"],
    ["fails", { outcome: "fail", detail: { error: "boom" } }, "failed"],
    ["asks a question", { outcome: "needs_input", detail: {} }, "needs_input"],
  ] as const)("a writer that %s is no gate: the other lands, the ordinary run goes on", async (_, ended, why) => {
    const r = await run({ answer: (w) => (w.steps[0] === 1 ? ({ ...ended } as StageResult) : passed(w.steps)) });
    expect(r.of("dropped")).toEqual([expect.objectContaining({ steps: [1, 2, 3, 4], why })]);
    expect(committed(r.resumed)).toEqual([5, 6, 7, 8]);
    expect(r.result.outcome).toBe("pass");
    expect(r.ordinary).toHaveLength(1);
  });

  it("ends the stage held, escalated with guard_blocked, when a writer's guard blocked a call: no ordinary run, and nothing lands after it", async () => {
    const held = { outcome: "escalated", detail: { escalation: "guard_blocked", reason: "The stage guard blocked 1 tool call(s).", guard: { blocked: 1 }, options: [] } } as StageResult;
    const r = await run({ answer: async (w) => (w.steps[0] === 1 ? held : (await new Promise((res) => setTimeout(res, 20)), passed(w.steps))) });
    expect(r.result).toMatchObject({ outcome: "escalated", detail: { escalation: "guard_blocked" } });
    expect(r.ordinary).toHaveLength(0);
    expect(committed(r.resumed)).toEqual([]);
    expect(r.of("landed")).toEqual([]);
  });

  it("drops a writer that throws, or passes with no commits", async () => {
    const thrown = await run({ answer: (w) => { if (w.steps[0] === 1) throw new Error("docker"); return passed(w.steps); } });
    expect(thrown.of("dropped")).toEqual([expect.objectContaining({ why: "failed" })]);
    expect(removed(thrown.log)).toHaveLength(2);
    const empty = await run({ over: (d) => ({ git: { ...d.git, takeHelperCommits: async (c, p, t, s, b, options) => (s === 1 ? { ok: true, tip: b, commits: [] } : d.git.takeHelperCommits(c, p, t, s, b, options)) } }) });
    expect(empty.of("dropped")).toEqual([expect.objectContaining({ why: "no_commits" })]);
  });

  it("drops a writer when the branch moved under it, and starts no more", async () => {
    const r = await run({ groups: [[1, 2], [3, 4], [5, 6], [7, 8]], over: (d) => ({ git: { ...d.git, landPicked: async () => ({ ok: false, reason: "moved" }) } }) });
    expect(r.of("dropped").map((p) => p.why)).toEqual(["branch_moved", "branch_moved"]);
    expect(r.phase.at(-1)).toMatchObject({ state: "end", why: "branch_moved" });
  });

  it.each([
    ["rate_limited", { outcome: "fail", rateLimited: true, detail: {} }],
    ["test_change", { outcome: "test_change", detail: { request: "t" } }],
  ] as const)("a %s ends the phase: no new writer starts, the running one lands, the ordinary run meets it", async (why, ended) => {
    const r = await run({ groups: [[1, 2], [3, 4], [5, 6], [7, 8]], answer: async (w) => {
      if (w.steps[0] === 1) return { ...ended } as StageResult;
      await new Promise((done) => setTimeout(done, 20));
      return passed(w.steps);
    } });
    expect(r.writers.map((w) => w.steps[0])).toEqual([1, 3]);
    expect(r.of("dropped")).toEqual([expect.objectContaining({ steps: [1, 2], why })]);
    expect(committed(r.resumed)).toEqual([3, 4]);
    expect(r.phase.at(-1)).toMatchObject({ state: "end", why });
    expect(r.result).toMatchObject({ outcome: "pass" });
    expect(r.result.rateLimited).toBeUndefined();
  });

  it("ends when nothing landed in a whole round", async () => {
    const r = await run({ groups: [[1], [2], [3], [4], [5], [6], [7], [8]], answer: () => ({ outcome: "fail", detail: { error: "no" } }) });
    expect(r.writers).toHaveLength(2);
    expect(r.phase.at(-1)).toMatchObject({ state: "end", why: "nothing_landed", landed: 0 });
    expect(r.ordinary).toHaveLength(1);
  });

  it("stops every writer and removes their workspaces on an abort, lands nothing more and starts no ordinary run", async () => {
    const abort = new AbortController();
    const r = await run({ context: { signal: abort.signal }, groups: [[1, 2], [3, 4], [5, 6, 7, 8]], answer: (w) => {
      if (w.steps[0] === 3) queueMicrotask(() => abort.abort());
      return new Promise((done) => w.context.signal.addEventListener("abort", () => done(w.steps[0] === 1 ? passed(w.steps) : { outcome: "fail", detail: { error: "aborted" } })));
    } });
    expect(r.writers).toHaveLength(2);
    expect(r.of("landed")).toEqual([]);
    expect(r.of("dropped").map((p) => p.why)).toEqual(["aborted", "aborted"]);
    expect(removed(r.log)).toHaveLength(2);
    expect(r.ordinary).toEqual([]);
    expect(r.result).toMatchObject({ outcome: "fail", detail: { error: "aborted" } });
  });

  it("finishes a landing a restart cut in two before anything else runs, whatever the settings", async () => {
    const settled: string[] = [];
    const r = await run({ writers: 1, over: (d) => ({ git: { ...d.git, settleLanding: async (c) => void settled.push(c) } }) });
    expect(settled).toEqual([CARD]);
    expect(r.ordinary).toHaveLength(1);
    settled.length = 0;
    await run({ over: (d) => ({ git: { ...d.git, landPicked: async () => { throw new Error("half way"); }, settleLanding: async (c) => void settled.push(c) } }) });
    expect(settled).toEqual([CARD, CARD]);
  });
});

describe("the parallel phase: when there is none", () => {
  const untouched = (r: Awaited<ReturnType<typeof run>>) => {
    expect(r.writers).toEqual([]);
    expect(r.log).toEqual([]);
    expect(r.ordinary).toHaveLength(1);
    expect(r.result.detail?.writers).toBeUndefined();
  };
  it.each<[string, Setup]>([
    ["build.writers is 1", { writers: 1 }],
    ["fewer steps than build.parallel_min_steps are left", { min: 9 }],
    ["one group is left", { groups: [[1, 2, 3, 4, 5, 6, 7, 8]] }],
    ["the groups are a chain", { groups: [[1, 2], [3, 4], [5, 6, 7, 8]], needs: { 3: [1], 5: [4] } }],
    ["the run answers a failed sweep", { extra: { sweepFailures: [{ name: "t", tail: "x" }] } }],
    ["a restart attached to the run", { context: { resume: { container: "c", inputCommit: null } } }],
    ["the card has no plan", { context: { approvals: [] } }],
  ])("is exactly the ordinary run when %s", async (_, o) => {
    const r = await run(o);
    untouched(r);
    expect(r.events).toEqual([]);
  });

  it.each<[string, Setup]>([
    ["no_grouping", { over: () => ({ grouping: null }) }],
    ["no_workspace", { context: { task: { id: "11111111-2222-3333-4444-555555555555", repoPath: "/repo", route: "feature", worktreePath: null, branch: null } as never } }],
    ["uncommitted_work", { over: (d) => ({ git: { ...d.git, dirty: async () => ["src/half.ts"] } }) }],
    ["error", { over: () => ({ grouping: { ...groupingOf([]), groupsOf: () => { throw new Error("no"); } } }) }],
    ["error", { over: () => ({ ledger: async () => { throw new Error("db"); } }) }],
    ["no_groups", { over: () => ({ grouping: groupingOf([]) }) }],
    ["one_codex_login", { over: () => ({ room: async () => ({ writers: 1, why: "one_codex_login" as const }) }) }],
  ])("says why once (%s) and goes on to the ordinary run", async (why, o) => {
    const r = await run(o);
    untouched(r);
    expect(r.phase).toEqual([expect.objectContaining({ state: "skipped", why })]);
  });

  it("goes on to the ordinary run when no workspace can be made, or the settings cannot be read", async () => {
    const made = await run({ over: (d) => ({ workspaces: { ...d.workspaces, make: async () => { throw new Error("disk full"); } } }) });
    expect(made.of("dropped").map((p) => p.why)).toEqual(["workspace", "workspace"]);
    expect(made.ordinary).toHaveLength(1);
    const settings = await run({ over: () => ({ settings: async () => { throw new Error("yaml"); } }) });
    untouched(settings);
    expect(settings.phase).toEqual([expect.objectContaining({ state: "skipped", why: "error" })]);
  });

  it("is not stopped by an event that cannot be logged", async () => {
    const r = await run({ context: { emit: async () => { throw new Error("db"); } } });
    expect(r.result.outcome).toBe("pass");
    expect(r.log.filter((l) => l.startsWith("advance"))).toHaveLength(2);
  });

  it("never runs more than the settings' bound", async () => {
    const r = await run({ writers: 50, groups: [[1], [2], [3], [4], [5], [6], [7], [8]], answer: async (w) => (await new Promise((d) => setTimeout(d, 5)), passed(w.steps)) });
    expect(r.most).toBeLessThanOrEqual(MAX_WRITERS);
  });
});

describe("the parallel phase: what it costs", () => {
  it("adds each writer's turns, cost and tokens to the run once, dropped writers included", async () => {
    const r = await run({ answer: (w) => passed(w.steps, w.steps[0] === 1 ? { outcome: "fail" } : {}) });
    expect(r.result.usage).toMatchObject({ turns: 7, costUsd: 4, tokens: { input: 21, output: 11 } });
  });

  it("counts elapsed time, not the writers' sum, against the minutes the ordinary run has left", async () => {
    let clock = 0;
    const r = await run({ context: { budgetMinutes: 60 }, over: () => ({ now: () => clock }), answer: async (w) => {
      await new Promise((d) => setTimeout(d, 5));
      clock = 20 * 60_000;
      return passed(w.steps);
    } });
    expect(r.writers[0]!.context.budgetMinutes).toBe(60);
    expect(r.ordinary[0]!.budgetMinutes).toBe(40);
  });

  it("stops where Build's budget would have: the minutes are gone after the phase", async () => {
    let clock = 0;
    const r = await run({ context: { budgetMinutes: 10 }, over: () => ({ now: () => clock }), answer: async (w) => ((clock = 11 * 60_000), passed(w.steps)) });
    expect(r.ordinary).toEqual([]);
    expect(r.result).toMatchObject({ outcome: "escalated", detail: { budgetSpent: true }, usage: { turns: 4 } });
  });

  it("keeps the ledger's rows: a landed writer's with the branch's commits, a dropped one's without a commit, and none of its other events", async () => {
    const rows = (step: number) => ["slice.red", "slice.green", "slice.committed", "guard.stop"].map((kind) => ({ at: "t", kind, payload: { id: step, commit: kind === "slice.committed" ? own(step) : null } }));
    const r = await run({ answer: (w) => passed(w.steps, { ...(w.steps[0] === 5 ? { outcome: "fail" as const } : {}), events: rows(w.steps[0]!) }) });
    const kinds = (r.result.events ?? []).map((e) => [e.kind, e.payload.id, e.payload.commit]);
    expect(kinds).toContainEqual(["slice.committed", 1, pickedOf(own(1))]);
    expect(kinds).toContainEqual(["slice.red", 5, null]);
    expect(kinds.filter(([kind, id]) => kind === "slice.committed" && id === 5)).toEqual([]);
    expect(kinds.some(([kind]) => kind === "guard.stop")).toBe(false);
  });
});

describe("the parallel phase: groups that need others", () => {
  const foundation: Setup = { groups: [[1], [2, 3, 4], [5, 6, 7], [8]], needs: { 2: [1], 5: [1], 8: [4, 7] } };
  const bases = (into: Record<number, string>): Setup["over"] => (d) => ({ workspaces: { ...d.workspaces, make: async (c, base, t, s, a) => ((into[s] = base[0]!), d.workspaces.make(c, base, t, s, a)) } });

  it("runs a foundation alone, then what needed it at once from the new tip, then what needed those", async () => {
    const from: Record<number, string> = {};
    const r = await run({ ...foundation, over: bases(from), answer: async (w) => (await new Promise((d) => setTimeout(d, 5)), passed(w.steps)) });
    expect(r.writers.map((w) => w.steps[0])).toEqual([1, 2, 5, 8]);
    expect(from).toMatchObject({ 1: "0", 2: "1", 5: "1" });
    expect(["4", "7"]).toContain(from[8]);
    expect(r.most).toBe(2);
    expect(committed(r.resumed)).toEqual([1, 2, 3, 4, 5, 6, 7, 8]);
    expect(r.phase.at(-1)).toMatchObject({ why: "done", landed: 4 });
  });

  it("never starts a group whose needs did not land: it stays undone for the ordinary run", async () => {
    const r = await run({ ...foundation, answer: (w) => (w.steps[0] === 1 ? { outcome: "escalated", detail: {} } : passed(w.steps)) });
    expect(r.writers.map((w) => w.steps[0])).toEqual([1]);
    expect(r.phase.at(-1)).toMatchObject({ state: "end", why: "nothing_ready", landed: 0 });
    expect(r.ordinary).toHaveLength(1);
  });

  it("does not take a step for done because its writer finished: it must be committed in the ledger and on the branch", async () => {
    const notCommitted = await run({ ...foundation, answer: (w) => passed(w.steps, {}, w.steps[0] === 1 ? [] : w.steps) });
    expect(notCommitted.writers.map((w) => w.steps[0])).toEqual([1]);
    const notLogged = await run({ ...foundation, context: { emit: async (_: string, p: Record<string, unknown>) => { if (p.state === "landed") throw new Error("db"); } } });
    expect(notLogged.writers.map((w) => w.steps[0])).toEqual([1]);
    expect(notLogged.ordinary).toHaveLength(1);
  });

  it("starts at once on what an earlier run already committed", async () => {
    const ledger: Ledger = { schema: 1, slices: [{ id: 1, title: "Step 1", status: "committed", commit: hex("d") }] };
    const r = await run({ ...foundation, ledger, min: 7, answer: async (w) => (await new Promise((d) => setTimeout(d, 5)), passed(w.steps)) });
    expect(r.writers.map((w) => w.steps[0])).toEqual([2, 5, 8]);
  });

  it("everTwoReady: whether two groups are ever ready at once", () => {
    const g = (steps: number[], needs: number[] = []): StepGroupLike => ({ steps, files: [], estLoc: 1, needs });
    const none = new Set<number>();
    expect(everTwoReady([g([1]), g([2])], none)).toBe(true);
    expect(everTwoReady([g([1]), g([2], [1]), g([3], [1])], none)).toBe(true);
    expect(everTwoReady([g([1]), g([2], [1]), g([3], [2])], none)).toBe(false);
    expect(everTwoReady([g([2], [1]), g([3], [1])], new Set([1]))).toBe(true);
    expect(everTwoReady([g([1], [2]), g([2], [1])], none)).toBe(false);
    expect(everTwoReady([g([1])], none)).toBe(false);
    expect(everTwoReady([], none)).toBe(false);
  });
});

describe("the parallel phase with the real grouping", () => {
  const plan: Slice[] = [
    { ...slice(1), needs: [] },
    ...Array.from({ length: 8 }, (_, i) => ({ ...slice(i + 2), needs: [1] })),
    { title: "Docs and the whole-branch checks", est_loc: 10, touchpoints: [], acceptance: [], needs: [1, 2, 3, 4, 5, 6, 7, 8, 9] },
  ];

  it("builds the foundation, then its leaves two at a time, then the step that needs them all", async () => {
    const r = await run({
      over: () => ({ grouping: { groupsOf, remaining, independent } }),
      context: { approvals: [{ kind: "awaiting_approval", decision: "approved", requested: { brief: "b", criteria: [], assumptions: [], slices: plan } }] as never },
      answer: async (w) => (await new Promise((d) => setTimeout(d, 5)), passed(w.steps)),
    });
    const order = r.writers.map((w) => w.steps);
    expect(order[0]).toEqual([1]);
    expect(order.at(-1)).toEqual([10]);
    expect(order).toHaveLength(10);
    expect(r.most).toBe(2);
    expect(r.phase.at(-1)).toMatchObject({ why: "done", landed: 10 });
  });

  it("leaves a plan from before `needs` to the ordinary run", async () => {
    const r = await run({ over: () => ({ grouping: { groupsOf, remaining, independent } }) });
    expect(r.writers).toEqual([]);
    expect(r.ordinary).toHaveLength(1);
  });
});

describe("writerRoom: what the host and the logins can give", () => {
  const size = { cpu: 4, memoryGb: 8 };
  it("is the setting when the host can give that many containers of the repository's size, or could not be read", () => {
    expect(writerRoom({ writers: 2, size, host: { cpus: 12, memoryGb: 24 }, writing: false, exclusiveLogin: false })).toEqual({ writers: 2 });
    expect(writerRoom({ writers: 3, size, host: null, writing: false, exclusiveLogin: false })).toEqual({ writers: 3 });
  });
  it("is what fits otherwise, unless the repository sets a size for writing", () => {
    expect(writerRoom({ writers: 3, size, host: { cpus: 12, memoryGb: 24 }, writing: false, exclusiveLogin: false })).toEqual({ writers: 2, why: "host_capacity" });
    expect(writerRoom({ writers: 2, size, host: { cpus: 8, memoryGb: 12 }, writing: false, exclusiveLogin: false })).toEqual({ writers: 1, why: "host_capacity" });
    expect(writerRoom({ writers: 2, size, host: { cpus: 8, memoryGb: 12 }, writing: true, exclusiveLogin: false })).toEqual({ writers: 2 });
  });
  it("is one on a login only one run can hold", () => {
    expect(writerRoom({ writers: 2, size, host: null, writing: true, exclusiveLogin: true })).toEqual({ writers: 1, why: "one_codex_login" });
  });
});
