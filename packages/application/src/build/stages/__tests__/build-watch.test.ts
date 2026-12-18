// The build watch follows an implementing run's /out while the container runs: a slice turned
// committed is pushed as it lands, so a killed container never loses a green slice.
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { type CheckContext, guardRequestCanon } from "@hardness/contracts";
import { createHash } from "node:crypto";

import { type Learned, tagged } from "@application/agents/decision-truth.ts";
import type { HelperAnswer, McpAnswer, PickAnswer, SlotAnswer } from "../build-watch.ts";
import { type Decide, MAX_CARD_SEARCHES, MAX_GUARD_REQUESTS, MAX_HELPER_REQUESTS, MAX_LOOP_REQUESTS, MAX_MAILBOX_BYTES, MAX_MCP_REQUESTS, MAX_PICK_REQUESTS, MAX_REDS_PER_SLICE, MAX_SCOPE_REQUESTS, MAX_SLOT_REQUESTS, NOTE_TAIL, buildChecks, buildWatch, cardSearchAnswers, judgeRedCheck, loopAnswers, readMailbox, writeMailbox, writeMailboxFile } from "../build-watch.ts";

const ledger = (slices: Array<{ id: number; status: string; commit?: string | null }>) =>
  JSON.stringify({ schema: 1, slices: slices.map((s) => ({ id: s.id, title: `slice ${s.id}`, status: s.status, commit: s.commit ?? null })) });

const settle = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
/** Waits until the check holds, for at most `ms`: a busy machine makes a fixed wait too short. */
const until = async (check: () => boolean, ms = 3000): Promise<void> => {
  for (const start = Date.now(); !check() && Date.now() - start < ms; ) await settle(5);
};

describe("buildWatch", () => {
  it("calls onCommitted once per slice that became committed, and never again for the same slice", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-watch-"));
    writeFileSync(join(out, "ledger.json"), ledger([{ id: 1, status: "red" }]));
    const committed: number[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async (slice) => void committed.push(slice.id) });
    writeFileSync(join(out, "ledger.json"), ledger([{ id: 1, status: "committed", commit: "abc" }]));
    await until(() => committed.length >= 1);
    expect(committed).toEqual([1]);
    writeFileSync(join(out, "ledger.json"), ledger([{ id: 1, status: "committed", commit: "abc" }, { id: 2, status: "committed", commit: "def" }]));
    await until(() => committed.length >= 2);
    expect(committed).toEqual([1, 2]);
    writeFileSync(join(out, "ledger.json"), "{ not json");
    await settle(30);
    await watch.stop();
    writeFileSync(join(out, "ledger.json"), ledger([{ id: 3, status: "committed", commit: "ghi" }]));
    await settle(30);
    expect(committed).toEqual([1, 2]);
  });
});

describe("the watch's heartbeat", () => {
  it("calls onAlive on its first tick and then at most once per aliveEvery while it runs, and not after it stops", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-watch-"));
    let beats = 0;
    const startedAt = Date.now();
    const watch = buildWatch({ outDir: out, every: 5, aliveEvery: 40, onAlive: () => void beats++, onCommitted: async () => {} });
    await settle(130);
    await watch.stop();
    const elapsed = Date.now() - startedAt;
    expect(beats).toBeGreaterThanOrEqual(1);
    // One beat on the first tick, then at most one for each aliveEvery that went by: a slow machine makes fewer beats, never more.
    expect(beats).toBeLessThanOrEqual(Math.floor(elapsed / 40) + 1);
    const after = beats;
    await settle(60);
    expect(beats).toBe(after);
  });
});

describe("the watch's no-progress stop", () => {
  const MINUTE = 60_000;
  const clock = () => {
    let now = 1_000_000;
    return { now: () => now, advance: (minutes: number) => void (now += minutes * MINUTE) };
  };

  it("stops a run once, with what it was doing, when the limit passes with nothing improved", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-watch-"));
    writeFileSync(join(out, "ledger.json"), redLedger("FAIL cart.test.ts: expected 2, got 3\nat line 4"));
    const time = clock();
    const stops: Array<{ reason: string; failing?: string; tried: string[]; options: string[] }> = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, noProgress: { minutes: 45, clock: time.now, onStop: (stop) => void stops.push(stop) } });
    watch.observe("→ Bash run the suite");
    await settle(40);
    time.advance(44);
    await settle(30);
    expect(stops).toEqual([]);
    time.advance(2);
    await settle(30);
    await watch.stop();
    expect(stops).toHaveLength(1);
    expect(stops[0]!.reason).toContain("the run made no progress");
    expect(stops[0]!.reason).toContain("→ Bash run the suite");
    expect(stops[0]!.failing).toBe("FAIL cart.test.ts: expected 2, got 3");
    expect(stops[0]!.options).toHaveLength(1);
  });

  it("does not count the minutes a command waits for its run slot, and takes a failing command that passes as progress", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-watch-"));
    mkdirSync(join(out, "checks"), { recursive: true });
    const time = clock();
    const stops: unknown[] = [];
    let open: () => void = () => {};
    const gate = new Promise<void>((resolve) => (open = resolve));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onSlotRequest: async () => (await gate, { ok: true, waitedMs: 0 }), onSlotRelease: async () => {}, noProgress: { minutes: 45, clock: time.now, onStop: (stop) => void stops.push(stop) } });
    const put = (name: string, body: object) => writeFileSync(join(out, "checks", name), JSON.stringify(body));
    put("slot-request-abcdef01-1.json", { n: 1, intent: "test" });
    await settle(60);
    time.advance(60);
    await settle(40);
    expect(stops).toEqual([]);
    open();
    await settle(40);
    put("slot-release-abcdef01-1.json", { n: 1, request: 1, command: "0123456789", ok: false });
    await settle(60);
    time.advance(40);
    put("slot-release-abcdef01-2.json", { n: 2, request: 2, command: "0123456789", ok: true });
    await settle(60);
    time.advance(40);
    await settle(40);
    expect(stops).toEqual([]);
    time.advance(6);
    await settle(40);
    await watch.stop();
    expect(stops).toHaveLength(1);
  });

  it("does not stop a run that committed, touched a new file or lowered a failing count within the limit", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-watch-"));
    writeFileSync(join(out, "ledger.json"), ledger([{ id: 1, status: "red" }]));
    const time = clock();
    const stops: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, noProgress: { minutes: 45, clock: time.now, onStop: (stop) => void stops.push(stop) } });
    await settle(30);
    time.advance(40);
    writeFileSync(join(out, "ledger.json"), ledger([{ id: 1, status: "committed", commit: "abc" }]));
    await settle(40);
    time.advance(40);
    watch.observe("→ Edit src/new-file.ts ·a1b2c3");
    await settle(30);
    time.advance(40);
    watch.fact({ kind: "failing", command: "suite", count: 5 });
    watch.fact({ kind: "failing", command: "suite", count: 4 });
    await settle(30);
    time.advance(40);
    await settle(30);
    await watch.stop();
    expect(stops).toEqual([]);
  });

  it("does not count the minutes of a run slot's wait, and is off at 0 minutes", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-watch-"));
    const time = clock();
    const stops: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, noProgress: { minutes: 45, clock: time.now, onStop: (stop) => void stops.push(stop) } });
    watch.fact({ kind: "slot_waiting" });
    time.advance(120);
    await settle(30);
    expect(stops).toEqual([]);
    watch.fact({ kind: "slot_granted" });
    time.advance(44);
    await settle(30);
    expect(stops).toEqual([]);
    await watch.stop();

    const off = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, noProgress: { minutes: 0, clock: time.now, onStop: (stop) => void stops.push(stop) } });
    time.advance(1000);
    await settle(30);
    await off.stop();
    expect(stops).toEqual([]);
  });
});

const redLedger = (note: string | null) => JSON.stringify({ schema: 1, slices: [{ id: 1, title: "Export", status: "red", commit: null, note }] });
const yes = (p = 0.95) => ({ value: true, p });
const no = (p = 0.05) => ({ value: false, p });
const unclear = { choice: "unclear", confidence: 0.5 };
const waitFor = async (path: string) => {
  for (let i = 0; i < 100 && !existsSync(path); i++) await settle(10);
  return existsSync(path) ? JSON.parse(readFileSync(path, "utf8")) : null;
};

function checks(out: string, decide: Decide | null, over: Partial<Parameters<typeof buildChecks>[0]> = {}) {
  return buildChecks({
    outDir: out,
    repoPath: "/repo",
    worktree: "/wt",
    inputCommit: "base",
    slices: [{ title: "Export", est_loc: 10, touchpoints: ["src/a.ts"], acceptance: ["returns csv"] }],
    planned: ["src/a.ts"],
    decide,
    overrides: {},
    git: { nameStatus: async () => "M\tsrc/a.ts\nA\tsrc/extra.ts", diff: async () => "diff --git a/src/a.ts b/src/a.ts\n--- a/src/a.ts\n+++ b/src/a.ts\n@@ -1 +1 @@\n+// TODO later" },
    ...over,
  });
}

describe("the files the implementer declared to scope_check", () => {
  it("still count as declared when the final answer leaves them out: the machine took the declaration when it was made", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true });
    // The final answer declared nothing: src/extra.ts is outside the plan.
    expect((await c.finalFacts([])).undeclared).toEqual(["src/extra.ts"]);
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [{ path: "src/extra.ts", reason: "its links broke with the move" }] });
    expect((await c.finalFacts([])).undeclared).toEqual([]);
  });
});

describe("files that are as a passed Build run left them", () => {
  const git = (since: string) => ({ nameStatus: async (from: string) => (from === "passed" ? since : "M\tsrc/a.ts\nA\tsrc/extra.ts\nA\tsrc/old.json"), diff: async () => "" });

  it("are not out of scope: a re-plan's steps name only what is left to do, and one changed since still is", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    expect((await checks(out, null, { planPresent: true, git: git("") }).finalFacts([])).undeclared).toEqual(["src/extra.ts", "src/old.json"]);
    expect((await checks(out, null, { planPresent: true, passedAt: "passed", git: git("M\tsrc/a.ts\nM\tsrc/extra.ts") }).finalFacts([])).undeclared).toEqual(["src/extra.ts"]);
    expect((await checks(out, null, { planPresent: true, passedAt: "passed", git: git("R100\tsrc/b.ts\tsrc/extra.ts") }).finalFacts([])).undeclared).toEqual(["src/extra.ts"]);
  });

  it("are not removed tests either: one gone when Build passed was removed by a plan that passed, and one removed or renamed away since still counts", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const removed = (since: string) => ({ nameStatus: async (from: string) => (from === "passed" ? since : "M\tsrc/a.ts\nD\tsrc/old.test.ts"), diff: async () => "" });
    const over = { planPresent: true, accepted: ["src/old.test.ts"] };
    expect((await checks(out, null, { ...over, git: removed("") }).finalFacts([])).removedTests).toEqual(["src/old.test.ts"]);
    expect((await checks(out, null, { ...over, passedAt: "passed", git: removed("M\tsrc/a.ts") }).finalFacts([])).removedTests).toEqual([]);
    expect((await checks(out, null, { ...over, passedAt: "passed", git: removed("D\tsrc/old.test.ts") }).finalFacts([])).removedTests).toEqual(["src/old.test.ts"]);
    expect((await checks(out, null, { ...over, passedAt: "passed", git: removed("R090\tsrc/old.test.ts\tsrc/new.ts") }).finalFacts([])).removedTests).toEqual(["src/old.test.ts"]);
  });

  it("still count as weakened when they are the tests step's own: a scenario test removed is never excused", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const git = { nameStatus: async (from: string) => (from === "passed" ? "" : "D\tsrc/cart.test.ts"), diff: async () => "" };
    const facts = await checks(out, null, { planPresent: true, passedAt: "passed", git, scenarioTests: [{ scenario: "S1", file: "src/cart.test.ts" }] }).finalFacts([]);
    expect(facts.weakened).toContain("S1");
  });

  it("excuses nothing when the passed commit cannot be read", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const broken = { ...git(""), nameStatus: async (from: string) => { if (from === "passed") throw new Error("bad object"); return "A\tsrc/extra.ts"; } };
    expect((await checks(out, null, { planPresent: true, passedAt: "passed", git: broken }).finalFacts([])).undeclared).toEqual(["src/extra.ts"]);
  });
});

describe("files earlier Build runs of the card declared", () => {
  it("stay declared: a later run measures the card's whole change, and need not declare them again (DISC-53: an accepted client types file read as undeclared)", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    expect((await checks(out, null, { planPresent: true }).finalFacts([])).undeclared).toEqual(["src/extra.ts"]);
    expect((await checks(out, null, { planPresent: true, accepted: ["src/extra.ts"] }).finalFacts([])).undeclared).toEqual([]);
  });

  it("include a file the machine settled in a conflict with the default branch; another file outside the plan still stops (DISCOVER-300)", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const git = { nameStatus: async () => "M\tsrc/a.ts\nM\tapps/client/src/main.tsx\nA\tsrc/extra.ts", diff: async () => "" };
    // Pipeline.acceptedOutOfMapOf adds the files of `card.conflicts_settled` to what the run is given as accepted.
    const facts = await checks(out, null, { planPresent: true, git, accepted: ["apps/client/src/main.tsx"] }).finalFacts([]);
    expect(facts.undeclared).toEqual(["src/extra.ts"]);
  });
});

describe("a scenario's red check", () => {
  const scenarioCheck: CheckContext = { kind: "red", scenario: { id: "S1", title: "t" }, exists: true, output: "TypeError: x is not a function" };

  it("judges with the same questions as a slice's red: a confident no is a problem, whatever the verdict", async () => {
    const seen: unknown[] = [];
    const decide: Decide = async (pack, check, repo) => (seen.push([pack, check, repo]), { right_reason: no(), not_tautological: yes(), fails_at: unclear });
    const answer = await judgeRedCheck(decide, scenarioCheck, "/repo", {});
    expect(seen).toEqual([["red_check", scenarioCheck, "/repo"]]);
    expect(answer.verdict).not.toBe("proceed");
    expect(answer.problems).toEqual([expect.stringContaining("reason other than the missing behaviour")]);
  });

  it("leaves a waived question out of the verdict and the problems, and still judges the others (a missing module the plan creates)", async () => {
    const wrongReasonOnly: Decide = async () => ({ right_reason: no(), not_tautological: yes(), fails_at: unclear });
    expect(await judgeRedCheck(wrongReasonOnly, scenarioCheck, "/repo", {}, undefined, ["right_reason"])).toMatchObject({ verdict: "proceed", problems: [] });
    const tautological: Decide = async () => ({ right_reason: no(), not_tautological: no(), fails_at: unclear });
    const answer = await judgeRedCheck(tautological, scenarioCheck, "/repo", {}, undefined, ["right_reason"]);
    expect(answer.verdict).not.toBe("proceed");
    expect(answer.problems).toEqual([expect.stringContaining("would still pass without the behaviour")]);
  });

  it("maps fails_at: setup_broken and before_body to a right-reason problem, outcome_assertion and unclear to none, and says how sure the asking was", async () => {
    const at = (choice: string, over: Record<string, unknown> = {}): Decide => async () => ({ right_reason: yes(0.97), not_tautological: yes(0.9), fails_at: { choice, confidence: 0.9 }, ...over });
    for (const choice of ["setup_broken", "before_body"]) {
      const answer = await judgeRedCheck(at(choice), scenarioCheck, "/repo", {});
      expect(answer.problems).toEqual([expect.stringContaining("reason other than the missing behaviour")]);
      expect(answer.failsAt).toBe(choice);
    }
    for (const choice of ["outcome_assertion", "unclear"]) expect(await judgeRedCheck(at(choice), scenarioCheck, "/repo", {})).toMatchObject({ verdict: "proceed", problems: [], failsAt: choice, confidence: 0.9 });
    // The planned-module waiver still applies, and a setup that needs the change is the setup send-back (a right-reason problem too).
    expect((await judgeRedCheck(at("before_body"), scenarioCheck, "/repo", {}, undefined, ["right_reason"])).problems).toEqual([]);
    expect((await judgeRedCheck(at("setup_needs_change"), scenarioCheck, "/repo", {})).problems).toEqual([expect.stringContaining("reason other than the missing behaviour")]);
  });

  it("is skipped, with no problem, when no decision can run or it throws", async () => {
    expect(await judgeRedCheck(null, scenarioCheck, "/repo", {})).toEqual({ verdict: "skipped", problems: [] });
    expect(await judgeRedCheck((async () => { throw new Error("down"); }) as Decide, scenarioCheck, "/repo", {})).toEqual({ verdict: "skipped", problems: [] });
  });
});

describe("build checks", () => {
  it("answers a red slice in checks/red-<id>.json: the judged verdict, and a flag when an answer says no", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const asked: unknown[] = [];
    const decide: Decide = async (pack, check, repo) => {
      asked.push({ pack, check, repo });
      return { right_reason: no(), not_tautological: yes(), fails_at: unclear };
    };
    const c = checks(out, decide);
    writeFileSync(join(out, "ledger.json"), redLedger("AssertionError: expected 404 to be 200"));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onRed: c.onRed });
    const answer = await waitFor(join(out, "checks", "red-1.json"));
    await watch.stop();
    expect(asked).toEqual([{ pack: "red_check", repo: "/repo", check: { kind: "red", slice: { id: 1, title: "Export", acceptance: ["returns csv"] }, output: "AssertionError: expected 404 to be 200" } }]);
    expect(answer.verdict).not.toBe("proceed");
    expect(answer.problems).toEqual([expect.stringContaining("reason other than the missing behaviour")]);
  });

  it("waives right_reason for a slice's red on a module the plan creates, as the tests step does, and still asks if the test is tautological", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const decide: Decide = async () => ({ right_reason: no(), not_tautological: yes(), fails_at: unclear });
    const c = checks(out, decide, { slices: [{ title: "Export", est_loc: 10, touchpoints: ["src/new/export.ts"], acceptance: ["returns csv"] }] });
    await c.onRed({ id: 1, title: "Export", status: "red", commit: null, note: "Error: Cannot find module './export' imported from src/new/export.test.ts" } as never);
    const planned = JSON.parse(readFileSync(join(out, "checks", "red-1.json"), "utf8"));
    expect(planned.problems).toEqual([]);
    // A missing module the plan does not name is still a wrong reason.
    await c.onRed({ id: 1, title: "Export", status: "red", commit: null, note: "Error: Cannot find module './other' imported from src/other.test.ts" } as never);
    expect(JSON.parse(readFileSync(join(out, "checks", "red-1.json"), "utf8")).problems).toEqual([expect.stringContaining("reason other than the missing behaviour")]);
  });

  it("tells the implementer a tautological red without naming holdsToday, which is the tests step's field", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, async () => ({ right_reason: yes(), not_tautological: no(), fails_at: unclear }));
    await c.onRed({ id: 1, title: "Export", status: "red", commit: null, note: "AssertionError: expected 0 to be 0" } as never);
    const answer = JSON.parse(readFileSync(join(out, "checks", "red-1.json"), "utf8"));
    expect(answer.problems).toEqual([expect.stringContaining("checks its own setup")]);
    expect(JSON.stringify(answer)).not.toContain("holdsToday");
  });

  it("asks once per red, and again when the slice leaves red and comes back", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const reds: number[] = [];
    writeFileSync(join(out, "ledger.json"), redLedger("AssertionError: first failure here"));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onRed: async (s) => void reds.push(s.id) });
    await settle(40);
    expect(reds).toEqual([1]);
    writeFileSync(join(out, "ledger.json"), JSON.stringify({ schema: 1, slices: [{ id: 1, title: "Export", status: "green", commit: null }] }));
    await settle(30);
    writeFileSync(join(out, "ledger.json"), redLedger("AssertionError: first failure here"));
    await settle(40);
    await watch.stop();
    expect(reds).toEqual([1, 1]);
  });

  it("tells the truth of each judged red once the slice commits: a red the test was rewritten after was wrong, the last one was a true red", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const told: Learned[] = [];
    let n = 0;
    const decide: Decide = async () => tagged({ answer: { right_reason: yes(), not_tautological: yes(), fails_at: unclear }, recordId: `red-${++n}` });
    const c = checks(out, decide, { truth: { learned: async (fact) => (told.push(fact), true) }, taskId: "task-4" });
    const slice = { id: 1, title: "Export", status: "red", commit: null, note: "AssertionError: first failure" } as never;
    await c.onRed(slice);
    await c.onRed({ ...(slice as object), note: "AssertionError: after the rewrite" } as never);
    await c.onGreen({ id: 1, title: "Export", status: "committed", commit: "abc" } as never);
    await c.onGreen({ id: 1, title: "Export", status: "committed", commit: "abc" } as never);
    expect(told).toEqual([
      { pack: "red_check", recordId: "red-1", label: { right_reason: { value: false } }, source: "slice_green", kind: "fact", taskId: "task-4" },
      { pack: "red_check", recordId: "red-2", label: { right_reason: { value: true } }, source: "slice_green", kind: "fact", taskId: "task-4" },
    ]);
  });

  it("answers a scope request with the facts and the judged verdict", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const seen: unknown[] = [];
    const decide: Decide = async (_pack, check) => {
      seen.push(check);
      return { planned_or_declared: no(), no_new_dependency: yes(), no_secret_or_pii: yes(), no_test_removed: yes(), no_todo: no(), unrelated_refactors: yes() };
    };
    const c = checks(out, decide);
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onScopeRequest: c.onScopeRequest });
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(join(out, "checks", "scope-request.json"), JSON.stringify({ diffSummary: "adds export", outOfMap: [{ path: "src/util.ts", reason: "helper" }] }));
    const answer = await waitFor(join(out, "checks", "scope.json"));
    await watch.stop();
    expect(answer.facts).toMatchObject({ changed: ["src/a.ts", "src/extra.ts"], undeclared: ["src/extra.ts"], todos: ["src/a.ts: // TODO later"] });
    expect(answer.problems).toHaveLength(2);
    expect(answer.verdict).not.toBe("proceed");
    expect(seen).toEqual([expect.objectContaining({ kind: "scope", planned: ["src/a.ts"], declared: [{ path: "src/util.ts", reason: "helper" }], diffSummary: "adds export", undeclared: ["src/extra.ts"] })]);
  });

  it("names the files in each problem and one action, from the facts", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const decide: Decide = async () => ({ planned_or_declared: no(), no_new_dependency: yes(), no_secret_or_pii: yes(), no_test_removed: yes(), no_todo: no(), unrelated_refactors: no() });
    const c = checks(out, decide);
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [] });
    const answer = JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8"));
    expect(answer.problems.some((p: string) => p.includes("src/extra.ts") && p.includes("Revert"))).toBe(true);
    expect(answer.problems.some((p: string) => p.includes("src/a.ts: // TODO later"))).toBe(true);
    expect(answer.problems.some((p: string) => p.includes("unrelated refactor") && p.endsWith("Revert it."))).toBe(true);
  });

  it("tells a parallel writer that another writer holds a file, not the implementer", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const commitFiles = async () => [{ sha: "c1", files: ["src/a.ts"] }];
    const c = checks(out, async () => ({ planned_or_declared: yes(), no_new_dependency: yes(), no_secret_or_pii: yes(), no_test_removed: yes(), no_todo: yes(), unrelated_refactors: yes() }), { planPresent: true, locks: () => ({ other: ["src/a.ts"], owner: "writer" }), git: { nameStatus: async () => "M\tsrc/a.ts", diff: async () => "", commitFiles } });
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [] });
    const answer = JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8"));
    expect(answer.problems[0]).toContain("src/a.ts");
    expect(answer.problems[0]).toContain("another writer");
    expect(answer.facts.lockedTouched).toEqual([{ path: "src/a.ts", owner: "writer" }]);
  });

  it("says an unrelated refactor the check found, apart from the facts, and keeps what was judged for the final severity", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const decide: Decide = async () => ({ planned_or_declared: yes(), no_new_dependency: yes(), no_secret_or_pii: yes(), no_test_removed: yes(), no_todo: yes(), unrelated_refactors: no() });
    const c = checks(out, decide);
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onScopeRequest: c.onScopeRequest });
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(join(out, "checks", "scope-request.json"), JSON.stringify({ diffSummary: "adds export and renames helpers", outOfMap: [] }));
    const answer = await waitFor(join(out, "checks", "scope.json"));
    await watch.stop();
    expect(answer.problems).toEqual([expect.stringContaining("src/extra.ts"), expect.stringContaining("TODO"), expect.stringContaining("unrelated refactor")]);
    expect(await c.lastJudged()).toEqual(["unrelated_refactor"]);
  });

  it("answers the questions the diff answers from the facts, whatever the model says; the model keeps the two that need judgment", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const asked: unknown[] = [];
    const decide: Decide = async (pack, check) => (asked.push([pack, check]), { planned_or_declared: yes(), no_todo: yes(), no_secret_or_pii: yes(), unrelated_refactors: yes() });
    const c = checks(out, decide);
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [] });
    const answer = JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8"));
    expect(answer.problems).toHaveLength(2);
    expect(answer.problems[0]).toContain("src/extra.ts");
    expect(answer.problems[1]).toContain("TODO");
    expect(answer.verdict).toBe("flag");
    expect(asked).toHaveLength(1);
  });

  it("words each code-owned fact as a problem: dependency, secret and removed test", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const git = { nameStatus: async () => "M\tsrc/a.ts\nD\tsrc/a.test.ts\nA\t.env", diff: async () => "diff --git a/package.json b/package.json\n--- a/package.json\n+++ b/package.json\n@@ -1 +1 @@\n+    \"left-pad-csv\": \"^1.0.0\"" };
    const c = checks(out, null, { planned: ["src/a.ts", "package.json"], planPresent: true, git });
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [] });
    const answer = JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8"));
    expect(answer.problems).toEqual(expect.arrayContaining([expect.stringContaining("removes a test"), expect.stringContaining("looks like a secret")]));
  });

  it("does not call the model when nothing is left for it to judge: no changed file, so no refactor and no declared reason", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    let calls = 0;
    const c = checks(out, async () => (calls++, { planned_or_declared: no(), unrelated_refactors: no() }), { git: { nameStatus: async () => "", diff: async () => "" } });
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [] });
    expect(calls).toBe(0);
    expect(JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8"))).toMatchObject({ verdict: "proceed", problems: [] });
    expect(await c.lastVerdict()).toBe("proceed");
    expect(await c.lastJudged()).toEqual([]);
  });

  it("judges a declared reason only when a declared file changed: a no on planned_or_declared is ignored otherwise", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const git = { nameStatus: async () => "M\tsrc/a.ts", diff: async () => "" };
    const decide: Decide = async () => ({ planned_or_declared: no(), unrelated_refactors: yes() });
    const c = checks(out, decide, { git });
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [{ path: "src/never-changed.ts", reason: "maybe" }] });
    expect(JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8"))).toMatchObject({ verdict: "proceed", problems: [] });
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [{ path: "src/a.ts", reason: "needed a helper" }] });
    expect(JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8")).problems).toEqual([expect.stringContaining("reason that does not justify")]);
  });

  it("records no truth for scope_check: the facts are no label for the model, which no longer answers them", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const learned: Learned[] = [];
    const decide: Decide = async () => tagged({ answer: { planned_or_declared: yes(), unrelated_refactors: yes() }, recordId: "rec-scope" });
    const c = checks(out, decide, { truth: { learned: async (fact) => (learned.push(fact), true) }, taskId: "task-1" });
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [] });
    expect(learned).toEqual([]);
  });

  it("answers skipped for the red, and still names what the facts hold for the scope, when no decision can run or it throws", async () => {
    for (const decide of [null, (async () => { throw new Error("no jev"); }) as Decide]) {
      const out = mkdtempSync(join(tmpdir(), "build-checks-"));
      const logged: string[] = [];
      const c = checks(out, decide, { log: (l) => void logged.push(l) });
      await c.onRed({ id: 1, title: "Export", status: "red", commit: null, note: "AssertionError: expected 404" });
      expect(JSON.parse(readFileSync(join(out, "checks", "red-1.json"), "utf8"))).toEqual({ verdict: "skipped", problems: [] });
      await c.onScopeRequest({ diffSummary: "x", outOfMap: [] });
      expect(JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8"))).toMatchObject({ verdict: "flag", problems: [expect.stringContaining("src/extra.ts"), expect.stringContaining("TODO")], facts: { undeclared: ["src/extra.ts"] } });
      expect(logged.length).toBe(decide ? 2 : 0);
    }
  });

  it("proceeds when every answer is a confident yes, and computes the final facts with the declared files", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const decide: Decide = async () => ({ right_reason: yes(), not_tautological: yes(), fails_at: unclear });
    const c = checks(out, decide);
    await c.onRed({ id: 1, title: "Export", status: "red", commit: null, note: "AssertionError: expected 404" });
    expect(JSON.parse(readFileSync(join(out, "checks", "red-1.json"), "utf8"))).toEqual({ verdict: "proceed", problems: [] });
    expect((await c.finalFacts([{ path: "src/extra.ts" }])).undeclared).toEqual([]);
    expect(await c.lastVerdict()).toBe("skipped");
  });
});

describe("bounds a run's checks", () => {
  const ledgerOf = (slices: Array<{ id: number; status: string; note?: string; commit?: string | null }>) =>
    JSON.stringify({ schema: 1, slices: slices.map((s) => ({ id: s.id, title: `slice ${s.id}`, status: s.status, commit: s.commit ?? null, note: s.note ?? null })) });
  const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

  it("judges at most MAX_REDS_PER_SLICE reds of one slice and MAX_SCOPE_REQUESTS scope requests", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-watch-caps-"));
    mkdirSync(join(out, "checks"), { recursive: true });
    const reds: string[] = [];
    const requests: string[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onRed: async (s) => void reds.push(s.note ?? ""), onScopeRequest: async (r) => void requests.push(r.diffSummary) });
    for (const n of [1, 2, 3, 4]) {
      writeFileSync(join(out, "ledger.json"), ledgerOf([{ id: 1, status: "red", note: `attempt ${n} failed with a long enough note` }]));
      writeFileSync(join(out, "checks", "scope-request.json"), JSON.stringify({ diffSummary: `request ${n}`, outOfMap: [] }));
      await wait(40);
    }
    await watch.stop();
    expect(reds).toHaveLength(MAX_REDS_PER_SLICE);
    expect(requests).toHaveLength(MAX_SCOPE_REQUESTS);
  });

  it("hands the decision only the tail of a long red note, and keeps the verdict it gave in memory", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-watch-mem-"));
    const seen: CheckContext[] = [];
    const checks = buildChecks({
      outDir: out, repoPath: "/r", worktree: "/wt", inputCommit: "base", slices: [{ title: "s1", est_loc: 1, touchpoints: ["a.ts"], acceptance: ["ok"] }], planned: ["a.ts"],
      decide: async (pack, check) => {
        seen.push(check);
        return pack === "red_check"
          ? { right_reason: { value: true, p: 0.9 }, not_tautological: { value: true, p: 0.9 }, fails_at: unclear }
          : { planned_or_declared: { value: true, p: 0.9 }, no_new_dependency: { value: true, p: 0.9 }, no_secret_or_pii: { value: true, p: 0.9 }, no_test_removed: { value: true, p: 0.9 }, no_todo: { value: false, p: 0.1 }, unrelated_refactors: { value: true, p: 0.9 } };
      },
      overrides: {},
      git: { nameStatus: async () => "M\ta.ts", diff: async () => "diff --git a/a.ts b/a.ts\n--- a/a.ts\n+++ b/a.ts\n@@ -1 +1 @@\n+// TODO later\n" },
    });
    await checks.onRed({ id: 1, title: "s1", status: "red", commit: null, note: "x".repeat(10_000) });
    expect(seen[0]!.output!.length).toBeLessThanOrEqual(NOTE_TAIL);
    await checks.onScopeRequest({ diffSummary: "d", outOfMap: [] });
    expect(await checks.lastVerdict()).toBe("flag");
    writeFileSync(join(out, "checks", "scope.json"), JSON.stringify({ verdict: "proceed", problems: [] }));
    expect(await checks.lastVerdict()).toBe("flag");
  });
});

describe("the board search mailbox", () => {
  it("answers each query the triage agent writes with the cards of the task's own repository, as ids and titles only", async () => {
    const out = mkdtempSync(join(tmpdir(), "card-search-"));
    const asked: string[] = [];
    const answers = cardSearchAnswers({ outDir: out, search: async (query) => (asked.push(query), [{ id: "c1", title: "Export CSV", state: "triage" }]) });
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onCardSearch: answers.onCardSearch });
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(join(out, "checks", "card-search-request.json"), JSON.stringify({ query: "csv export", repoPath: "/some/other/repo" }));
    const answer = await waitFor(join(out, "checks", "card-search.json"));
    await watch.stop();
    expect(asked).toEqual(["csv export"]);
    expect(answer).toEqual({ verdict: "ok", problems: [], cards: [{ id: "c1", title: "Export CSV", state: "triage" }] });
  });

  it("answers at most MAX_CARD_SEARCHES queries per run and ignores a request with no text query", async () => {
    const out = mkdtempSync(join(tmpdir(), "card-search-caps-"));
    mkdirSync(join(out, "checks"), { recursive: true });
    const queries: string[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onCardSearch: async (q) => void queries.push(q) });
    writeFileSync(join(out, "checks", "card-search-request.json"), JSON.stringify({ query: 5 }));
    await settle(30);
    for (let n = 1; n <= MAX_CARD_SEARCHES + 2; n++) {
      writeFileSync(join(out, "checks", "card-search-request.json"), JSON.stringify({ query: `q${n}` }));
      await settle(30);
    }
    await watch.stop();
    expect(queries).toHaveLength(MAX_CARD_SEARCHES);
    expect(queries[0]).toBe("q1");
  });
});

describe("the loop judge's mailbox", () => {
  const NONCE = "a1b2c3d4";
  const file = (nonce: string, n: number) => `loop-request-${nonce}-${n}.json`;
  const answer = (out: string, n: number, nonce = NONCE) => join(out, "checks", `loop-answer-${nonce}-${n}.json`);
  const request = (out: string, n: number, body: unknown, nonce = NONCE) => {
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(join(out, "checks", file(nonce, n)), JSON.stringify(typeof body === "object" && body !== null && !("nonce" in body) && !("noNonce" in body) ? { nonce, n, ...body } : body));
  };
  const calm = { stuck: false, confidence: 0, cause: "productive" };

  it("hands each loop-request-<nonce>-<n>.json to the handler in order and writes its verdict as loop-answer-<nonce>-<n>.json", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    const seen: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onLoopRequest: async (r) => (seen.push(r), { stuck: r.n === 1, confidence: 0.9, cause: "repeating_failure" }) });
    request(out, 1, { digest: "turns=30" });
    expect(await waitFor(answer(out, 1))).toEqual({ stuck: true, confidence: 0.9, cause: "repeating_failure" });
    request(out, 2, { digest: "turns=40" });
    expect(await waitFor(answer(out, 2))).toEqual({ stuck: false, confidence: 0.9, cause: "repeating_failure" });
    await watch.stop();
    expect(seen).toEqual([{ n: 1, digest: "turns=30" }, { n: 2, digest: "turns=40" }]);
  });

  it("answers under the nonce of the request, and tells two nonces apart", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onLoopRequest: async () => calm });
    request(out, 1, { digest: "a" }, "00000001");
    request(out, 1, { digest: "b" }, "00000002");
    await waitFor(answer(out, 1, "00000001"));
    await waitFor(answer(out, 1, "00000002"));
    await watch.stop();
    expect(existsSync(answer(out, 1))).toBe(false);
  });

  it("leaves the requests an earlier container wrote unanswered, and answers the new ones", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    request(out, 1, { digest: "old" }, "deadbeef");
    request(out, 2, { digest: "old" }, "deadbeef");
    const seen: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onLoopRequest: async (r) => (seen.push(r), calm) });
    request(out, 1, { digest: "new" }, "cafef00d");
    await waitFor(answer(out, 1, "cafef00d"));
    await settle(30);
    await watch.stop();
    expect(seen).toEqual([{ n: 1, digest: "new" }]);
    expect(existsSync(answer(out, 1, "deadbeef"))).toBe(false);
    expect(existsSync(answer(out, 2, "deadbeef"))).toBe(false);
  });

  it("skips a request whose body names another nonce or number than its file, and counts it", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    const seen: unknown[] = [];
    const logs: string[] = [];
    const watch = buildWatch({ outDir: out, every: 5, log: (m) => logs.push(m), onCommitted: async () => {}, onLoopRequest: async (r) => (seen.push(r), calm) });
    request(out, 1, { nonce: "ffffffff", n: 1, digest: "x" });
    request(out, 2, { nonce: NONCE, n: 9, digest: "x" });
    request(out, 3, { nonce: NONCE, n: 3, digest: "ok" });
    await waitFor(answer(out, 3));
    await watch.stop();
    expect(seen).toEqual([{ n: 3, digest: "ok" }]);
    expect(existsSync(answer(out, 1))).toBe(false);
    expect(existsSync(answer(out, 2))).toBe(false);
    expect(logs.filter((m) => m.includes("skipped"))).toHaveLength(2);
  });

  it("ignores files that are not requests of this shape", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    mkdirSync(join(out, "checks"), { recursive: true });
    for (const name of ["loop-request-1.json", "loop-request-ABCDEF12-1.json", "loop-request-a1b2c3d4-12345.json", "loop-request-a1b2c3d4-1.json.tmp", "loop-request-a1b2c3d4-0x.json"]) writeFileSync(join(out, "checks", name), JSON.stringify({ nonce: NONCE, n: 1, digest: "x" }));
    const seen: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onLoopRequest: async (r) => (seen.push(r), calm) });
    request(out, 1, { digest: "real" });
    await waitFor(answer(out, 1));
    await watch.stop();
    expect(seen).toEqual([{ n: 1, digest: "real" }]);
  });

  it("asks the judge about one request at a time, in the order of first sight and then n", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    const seen: number[] = [];
    let release: () => void = () => {};
    const first = new Promise<void>((resolve) => (release = resolve));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onLoopRequest: async (r) => (seen.push(r.n), r.n === 1 && (await first), calm) });
    request(out, 1, { digest: "a" });
    await settle(30);
    request(out, 3, { digest: "c" });
    request(out, 2, { digest: "b" });
    await settle(60);
    expect(seen).toEqual([1]);
    release();
    expect(await waitFor(answer(out, 3))).not.toBeNull();
    await watch.stop();
    expect(seen).toEqual([1, 2, 3]);
  });

  it("judges at most MAX_LOOP_REQUESTS requests per run, and says once that it ignores the rest", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    const seen: number[] = [];
    const logs: string[] = [];
    const watch = buildWatch({ outDir: out, every: 2, onCommitted: async () => {}, log: (m) => logs.push(m), onLoopRequest: async (r) => (seen.push(r.n), calm) });
    for (let n = 1; n <= MAX_LOOP_REQUESTS + 5; n++) request(out, n, { digest: "d" });
    await waitFor(answer(out, MAX_LOOP_REQUESTS));
    await settle(80);
    await watch.stop();
    expect(seen).toHaveLength(MAX_LOOP_REQUESTS);
    expect(existsSync(answer(out, MAX_LOOP_REQUESTS + 1))).toBe(false);
    expect(logs.filter((m) => m.includes("loop request limit"))).toHaveLength(1);
  });

  it("skips a request file that is not JSON or has a digest past the schema's limit, and counts it against the cap", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    const seen: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onLoopRequest: async (r) => (seen.push(r), calm) });
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(join(out, "checks", file(NONCE, 1)), "{not json");
    request(out, 2, { digest: "x".repeat(6001) });
    request(out, 3, { digest: "turns=30" });
    await waitFor(answer(out, 3));
    await watch.stop();
    expect(seen).toEqual([{ n: 3, digest: "turns=30" }]);
    expect(existsSync(answer(out, 1))).toBe(false);
    expect(existsSync(answer(out, 2))).toBe(false);
  });

  it("gives up on a request file that stays unreadable, and goes on to the next", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    const seen: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 3, onCommitted: async () => {}, onLoopRequest: async (r) => (seen.push(r), calm) });
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(join(out, "checks", file(NONCE, 1)), "x".repeat(MAX_MAILBOX_BYTES + 1));
    request(out, 2, { digest: "next" });
    await waitFor(answer(out, 2));
    await watch.stop();
    expect(seen).toEqual([{ n: 2, digest: "next" }]);
  });

  it("does not wait on a slow judge: a red slice is still answered, and nothing is written after the watch stops", async () => {
    const out = mkdtempSync(join(tmpdir(), "loop-watch-"));
    let release: () => void = () => {};
    const slow = new Promise<void>((resolve) => (release = resolve));
    const c = checks(out, async () => ({ right_reason: yes(), not_tautological: yes(), fails_at: unclear }));
    writeFileSync(join(out, "ledger.json"), redLedger("AssertionError: x"));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onRed: c.onRed, onLoopRequest: async () => (await slow, { stuck: true, confidence: 1, cause: "x" }) });
    request(out, 1, { digest: "d" });
    expect(await waitFor(join(out, "checks", "red-1.json"))).not.toBeNull();
    await watch.stop();
    release();
    await settle(30);
    expect(existsSync(answer(out, 1))).toBe(false);
  });
});

describe("loopAnswers", () => {
  const out = () => mkdtempSync(join(tmpdir(), "loop-answers-"));
  const stuck = (p = 0.9, choice = "repeating_failure") => ({ stuck: yes(p), cause: { choice, confidence: 0.8 } });
  const deps = (decide: Decide | null, over: Partial<Parameters<typeof loopAnswers>[0]> = {}) => ({ pack: "implementing", writable: true, repoPath: "/repo", decide, overrides: {}, ...over });

  it("asks loop_judge for the digest as data and answers stuck, with the judge's confidence and cause, for a confident yes", async () => {
    const asked: unknown[] = [];
    const decide: Decide = async (pack, check, repo) => (asked.push({ pack, check, repo }), pack === "loop_judge" ? stuck(0.92) : { redirect: "Read the failing test again." });
    const verdict = await loopAnswers(deps(decide)).onLoopRequest({ n: 1, digest: "turns=30 edit_churn=9\nRecent actions" });
    expect(verdict).toEqual({ stuck: true, confidence: 0.92, cause: "repeating_failure", redirect: "Read the failing test again." });
    expect(asked[0]).toEqual({ pack: "loop_judge", repo: "/repo", check: { kind: "loop", loop: { digest: "turns=30 edit_churn=9\nRecent actions", pack: "implementing", calls: 30 } } });
    expect(asked[1]).toMatchObject({ pack: "loop_redirect", check: { kind: "loop", loop: { cause: "repeating_failure", pack: "implementing" } } });
  });

  it("answers not stuck for a no, for a yes under the pack's bar, and for a cause it cannot read", async () => {
    const answers = [{ stuck: no(0.05), cause: { choice: "productive", confidence: 0.9 } }, { stuck: yes(0.6), cause: { choice: "repeating_failure", confidence: 0.9 } }, { stuck: yes(0.9) }];
    for (const answer of answers) {
      const calls: string[] = [];
      const verdict = await loopAnswers(deps(async (pack) => (calls.push(pack), answer))).onLoopRequest({ n: 1, digest: "turns=3" });
      expect(verdict.stuck).toBe(false);
      expect(calls).toEqual(["loop_judge"]);
      expect(verdict).not.toHaveProperty("redirect");
    }
    expect((await loopAnswers(deps(async () => ({ stuck: yes(0.9) }))).onLoopRequest({ n: 1, digest: "turns=3" })).cause).toBe("productive");
  });

  it("answers not stuck, never throwing, when no decision can run, the decision throws or the digest is empty", async () => {
    const calm = { stuck: false, confidence: 0, cause: "productive" };
    expect(await loopAnswers(deps(null)).onLoopRequest({ n: 1, digest: "turns=30" })).toEqual(calm);
    expect(await loopAnswers(deps((async () => { throw new Error("down"); }) as Decide)).onLoopRequest({ n: 1, digest: "turns=30" })).toEqual(calm);
    const asked: string[] = [];
    expect(await loopAnswers(deps(async (pack) => (asked.push(pack), stuck()))).onLoopRequest({ n: 1, digest: "" })).toEqual(calm);
    expect(asked).toEqual([]);
  });

  it("writes no redirect for a pack that is not writable: nothing could act on it", async () => {
    const asked: string[] = [];
    const verdict = await loopAnswers(deps(async (pack) => (asked.push(pack), stuck()), { writable: false })).onLoopRequest({ n: 1, digest: "turns=30" });
    expect(verdict).toMatchObject({ stuck: true, cause: "repeating_failure" });
    expect(verdict).not.toHaveProperty("redirect");
    expect(asked).toEqual(["loop_judge"]);
  });

  it("flattens the redirect to one paragraph and cuts it to 1,200 characters", async () => {
    const decide: Decide = async (pack) => (pack === "loop_judge" ? stuck() : { redirect: `  First line.\n\n- second   line\t${"x".repeat(2000)}` });
    const verdict = await loopAnswers(deps(decide)).onLoopRequest({ n: 1, digest: "turns=30" });
    expect(verdict.redirect).toHaveLength(1200);
    expect(verdict.redirect!.startsWith("First line. - second line xxx")).toBe(true);
    expect(verdict.redirect).not.toMatch(/[\n\t]/);
  });

  it("leaves the redirect out when the writer fails, answers nothing usable, or takes longer than its budget", async () => {
    const judge = (redirect: Decide): Decide => async (pack, check, repo) => (pack === "loop_judge" ? stuck() : redirect(pack, check, repo));
    for (const redirect of [(async () => { throw new Error("down"); }) as Decide, async () => ({}), async () => ({ redirect: "   " }), async () => ({ redirect: 5 })]) {
      const verdict = await loopAnswers(deps(judge(redirect))).onLoopRequest({ n: 1, digest: "turns=30" });
      expect(verdict).toMatchObject({ stuck: true });
      expect(verdict).not.toHaveProperty("redirect");
    }
    const started = Date.now();
    const slow = await loopAnswers(deps(judge(() => new Promise(() => {})), { redirectMs: 20 })).onLoopRequest({ n: 1, digest: "turns=30" });
    expect(slow).toMatchObject({ stuck: true, cause: "repeating_failure" });
    expect(slow).not.toHaveProperty("redirect");
    expect(Date.now() - started).toBeLessThan(1000);
  });
});

describe("the mailbox is read and written as the container's, not the machine's", () => {
  const out = () => {
    const dir = mkdtempSync(join(tmpdir(), "mailbox-"));
    mkdirSync(join(dir, "checks"));
    return dir;
  };

  it("reads a regular file of a request, and nothing for a file that is not there", async () => {
    const dir = out();
    writeFileSync(join(dir, "checks", "scope-request.json"), '{"diffSummary":"x"}');
    expect(await readMailbox(dir, "scope-request.json")).toBe('{"diffSummary":"x"}');
    expect(await readMailbox(dir, "card-search-request.json")).toBeNull();
  });

  it("refuses a request that is a symlink, even to a file with real content", async () => {
    const dir = out();
    const secret = join(dir, "secret.json");
    writeFileSync(secret, '{"query":"credential"}');
    symlinkSync(secret, join(dir, "checks", "card-search-request.json"));
    expect(await readMailbox(dir, "card-search-request.json")).toBeNull();
    // and the watch never hands it to a handler
    const asked: string[] = [];
    const watch = buildWatch({ outDir: dir, every: 5, onCommitted: async () => {}, onCardSearch: async (q) => void asked.push(q) });
    await settle(40);
    await watch.stop();
    expect(asked).toEqual([]);
  });

  it("refuses a request over 64 KiB, and takes one right at the limit", async () => {
    const dir = out();
    writeFileSync(join(dir, "checks", "scope-request.json"), "x".repeat(MAX_MAILBOX_BYTES + 1));
    expect(await readMailbox(dir, "scope-request.json")).toBeNull();
    writeFileSync(join(dir, "checks", "scope-request.json"), "x".repeat(MAX_MAILBOX_BYTES));
    expect((await readMailbox(dir, "scope-request.json"))?.length).toBe(MAX_MAILBOX_BYTES);
  });

  it("reads nothing when checks/ is itself a link out of the run folder", async () => {
    const dir = mkdtempSync(join(tmpdir(), "mailbox-link-"));
    const elsewhere = mkdtempSync(join(tmpdir(), "mailbox-elsewhere-"));
    writeFileSync(join(elsewhere, "scope-request.json"), "{}");
    symlinkSync(elsewhere, join(dir, "checks"));
    expect(await readMailbox(dir, "scope-request.json")).toBeNull();
    await expect(writeMailbox(dir, "scope.json", "{}")).rejects.toThrow(/not a directory/);
    expect(existsSync(join(elsewhere, "scope.json"))).toBe(false);
  });

  it("writes an answer over a leftover temp file, and never through a link the container left in its place", async () => {
    const dir = out();
    const target = join(dir, "victim.txt");
    writeFileSync(target, "untouched");
    symlinkSync(target, join(dir, "checks", ".scope.json.tmp"));
    await writeMailbox(dir, "scope.json", '{"verdict":"proceed"}');
    expect(readFileSync(target, "utf8")).toBe("untouched");
    expect(readFileSync(join(dir, "checks", "scope.json"), "utf8")).toBe('{"verdict":"proceed"}');
    expect(lstatSync(join(dir, "checks", "scope.json")).isFile()).toBe(true);
    writeFileSync(join(dir, "checks", ".scope.json.tmp"), "leftover");
    await writeMailbox(dir, "scope.json", '{"verdict":"flag"}');
    expect(readFileSync(join(dir, "checks", "scope.json"), "utf8")).toBe('{"verdict":"flag"}');
  });
});

describe("a deleted test the card's own branch wrote", () => {
  const nameStatus = "M\tdocs/README.md\nD\tcontracts/src/readme-ste.test.ts\nD\tcontracts/src/readme.test.ts";
  // The prose test carried scenario tags: its deletion removes them.
  const diff = ["diff --git a/contracts/src/readme-ste.test.ts b/contracts/src/readme-ste.test.ts", "deleted file mode 100644", "--- a/contracts/src/readme-ste.test.ts", "+++ /dev/null", "@@ -1,2 +0,0 @@", "-// @scenario:S1", "-it('x', () => {})"].join("\n");
  const repoFiles = async () => new Set(["contracts/src/readme.test.ts"]);

  it("on a docs-only run is neither a removed test, a lost scenario tag nor an undeclared change; a deleted test of the repo's stays all of those", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true, planned: ["docs/README.md"], git: { nameStatus: async () => nameStatus, diff: async () => diff }, repoFiles });
    const facts = await c.finalFacts([]);
    expect(facts.removedTests).toEqual(["contracts/src/readme.test.ts"]);
    expect(facts.undeclared).toEqual(["contracts/src/readme.test.ts"]);
    expect(facts.weakened).toEqual([]);
  });
  it("on a run that protects scenario tests keeps every check: a feature card's scenario test may not be deleted", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true, planned: ["docs/README.md"], scenarioTests: [{ scenario: "S1", file: "contracts/src/readme-ste.test.ts" }], git: { nameStatus: async () => nameStatus, diff: async () => diff }, repoFiles });
    const facts = await c.finalFacts([]);
    expect(facts.removedTests).toContain("contracts/src/readme-ste.test.ts");
    expect(facts.weakened).toContain("S1");
  });
  it("counts every deleted test when the machine cannot tell whose it is", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true, planned: ["docs/README.md"], git: { nameStatus: async () => nameStatus, diff: async () => diff } });
    expect((await c.finalFacts([])).removedTests).toEqual(["contracts/src/readme-ste.test.ts", "contracts/src/readme.test.ts"]);
  });
});

describe("the design tool mailbox", () => {
  const NONCE = "a1b2c3d4";
  const answer = (out: string, n: number, nonce = NONCE) => join(out, "checks", `mcp-answer-${nonce}-${n}.json`);
  const request = (out: string, n: number, nonce = NONCE, extra: object = {}) => {
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(join(out, "checks", `mcp-request-${nonce}-${n}.json`), JSON.stringify({ n, server: "fixture", tool: "echo", args: { text: "hi" }, ...extra }));
  };
  const ok = (text: string): McpAnswer => ({ ok: true, text, images: [], truncated: false });

  it("answers each mcp-request-<nonce>-<n>.json with the handler's answer, in order of n, one at a time", async () => {
    const out = mkdtempSync(join(tmpdir(), "mcp-watch-"));
    const seen: unknown[] = [];
    let release: () => void = () => {};
    const first = new Promise<void>((resolve) => (release = resolve));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onMcpRequest: async (r) => (seen.push(r), r.n === 1 && (await first), ok(`n${r.n}`)) });
    request(out, 1);
    await settle(30);
    request(out, 3);
    request(out, 2);
    await settle(50);
    expect(seen).toHaveLength(1);
    release();
    await waitFor(answer(out, 3));
    await watch.stop();
    expect(seen).toEqual([1, 2, 3].map((n) => ({ nonce: NONCE, n, server: "fixture", tool: "echo", args: { text: "hi" } })));
    expect(await waitFor(answer(out, 2))).toEqual(ok("n2"));
  });

  it("leaves a request already there when the watch starts unanswered", async () => {
    const out = mkdtempSync(join(tmpdir(), "mcp-watch-"));
    request(out, 1, "deadbeef");
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onMcpRequest: async (r) => ok(String(r.n)) });
    request(out, 1);
    await waitFor(answer(out, 1));
    await settle(30);
    await watch.stop();
    expect(existsSync(answer(out, 1, "deadbeef"))).toBe(false);
  });

  it("retries a half-written file, and skips one that names another number than its own", async () => {
    const out = mkdtempSync(join(tmpdir(), "mcp-watch-"));
    const seen: number[] = [];
    const watch = buildWatch({ outDir: out, every: 3, onCommitted: async () => {}, onMcpRequest: async (r) => (seen.push(r.n), ok("x")) });
    mkdirSync(join(out, "checks"), { recursive: true });
    request(out, 1, NONCE, { n: 9 });
    request(out, 2);
    await waitFor(answer(out, 2));
    await watch.stop();
    expect(seen).toEqual([2]);
    expect(existsSync(answer(out, 1))).toBe(false);
  });

  it("answers past MAX_MCP_REQUESTS with an error, without calling the handler, and reports each one", async () => {
    const out = mkdtempSync(join(tmpdir(), "mcp-watch-"));
    const seen: number[] = [];
    const capped: number[] = [];
    const watch = buildWatch({ outDir: out, every: 2, onCommitted: async () => {}, onMcpRequest: async (r) => (seen.push(r.n), ok("x")), onMcpCapped: (r) => capped.push(r.n) });
    for (let n = 1; n <= MAX_MCP_REQUESTS + 2; n++) request(out, n);
    await waitFor(answer(out, MAX_MCP_REQUESTS + 2));
    await watch.stop();
    expect(seen).toHaveLength(MAX_MCP_REQUESTS);
    expect(capped).toEqual([MAX_MCP_REQUESTS + 1, MAX_MCP_REQUESTS + 2]);
    expect(await waitFor(answer(out, MAX_MCP_REQUESTS + 1))).toEqual({ ok: false, error: "too many design tool calls in this run" });
  });
});

describe("scope_check and the files another agent holds", () => {
  const commitFiles = async () => [
    { sha: "mine", files: ["src/a.ts", "src/ui/Card.tsx"] },
    { sha: "picked1", files: ["src/ui/Card.tsx"] },
  ];

  it("answers with a locked_file blocker problem for a commit of this run that touches a locked file", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-locks-"));
    const c = checks(out, null, { planPresent: true, planned: ["src/a.ts", "src/ui/Card.tsx"], locks: () => ({ other: ["src/ui/Card.tsx"] }), picked: () => new Set(["picked1"]), git: { nameStatus: async () => "M\tsrc/a.ts", diff: async () => "", commitFiles } });
    await c.onScopeRequest({ diffSummary: "x", outOfMap: [] });
    const answer = JSON.parse(readFileSync(join(out, "checks", "scope.json"), "utf8"));
    expect(answer.verdict).toBe("flag");
    expect(answer.problems).toEqual([expect.stringContaining("src/ui/Card.tsx")]);
    expect(answer.facts.lockedTouched).toEqual([{ path: "src/ui/Card.tsx", owner: "ui-designer" }]);
  });

  it("counts a pick made during the run: the picked shas are read when asked, not when the checks are built", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-locks-late-"));
    const picked = new Set<string>();
    const c = checks(out, null, { planPresent: true, planned: ["src/a.ts", "src/ui/Card.tsx"], locks: () => ({ other: ["src/ui/Card.tsx"] }), picked: () => picked, git: { nameStatus: async () => "M\tsrc/a.ts", diff: async () => "", commitFiles: async () => [{ sha: "p", files: ["src/ui/Card.tsx"] }] } });
    expect((await c.finalFacts([])).lockedTouched).toHaveLength(1);
    picked.add("p");
    expect((await c.finalFacts([])).lockedTouched).toEqual([]);
  });

  it("reads each lock set's commits from its own base: a helper's lock never sees commits before the helper started", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-locks-since-"));
    const asked: string[] = [];
    const commitFiles = async (from: string) => (asked.push(from), from === "helperbase" ? [] : [{ sha: "old", files: ["src/ui/Card.tsx"] }]);
    const c = checks(out, null, { planPresent: true, planned: ["src/a.ts", "src/ui/Card.tsx"], locks: () => [{ other: ["src/ui/Card.tsx"], since: "helperbase" }], git: { nameStatus: async () => "M\tsrc/a.ts", diff: async () => "", commitFiles } });
    expect((await c.finalFacts([])).lockedTouched).toEqual([]);
    expect(asked).toEqual(["helperbase"]);
  });

  it("on the helper's run the locks are the implementer's and nothing counts as picked", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-locks-helper-"));
    const c = checks(out, null, { planPresent: true, planned: ["src/a.ts"], locks: () => ({ other: ["src/a.ts"], owner: "implementer" }), git: { nameStatus: async () => "M\tsrc/a.ts", diff: async () => "", commitFiles } });
    expect((await c.finalFacts([])).lockedTouched).toEqual([{ path: "src/a.ts", owner: "implementer" }]);
  });

  it("with no helper on the card the commits are never read and the facts have no locked files", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-nolocks-"));
    let read = 0;
    const c = checks(out, null, { planPresent: true, git: { nameStatus: async () => "M\tsrc/a.ts", diff: async () => "", commitFiles: async () => (read++, []) } });
    expect((await c.finalFacts([])).lockedTouched).toEqual([]);
    expect(read).toBe(0);
  });
});

describe("the helper and pick mailbox", () => {
  const NONCE = "a1b2c3d4";
  const SHA = "f".repeat(40);
  /** The three request kinds: file prefix, answer prefix, a valid body, and what the handler is called with. */
  const KINDS = [
    { kind: "helper", option: "onHelperRequest", req: "helper-request", ans: "helper-answer", body: { slice: 3, message: "match the frame" }, cap: MAX_HELPER_REQUESTS, capped: { ok: false, error: "too many helper requests in this run" } },
    { kind: "pick", option: "onPickRequest", req: "pick-request", ans: "pick-answer", body: { slice: 3, head: SHA }, cap: MAX_PICK_REQUESTS, capped: { ok: false, error: "too many pick requests in this run" } },
    { kind: "ack", option: "onPickAck", req: "pick-ack", ans: "pick-done", body: { slice: 3, head: SHA }, cap: MAX_PICK_REQUESTS, capped: { ok: false, reason: "too many pick acknowledgements in this run" } },
  ] as const;
  const file = (out: string, prefix: string, n: number, nonce = NONCE) => join(out, "checks", `${prefix}-${nonce}-${n}.json`);
  const write = (out: string, k: (typeof KINDS)[number], n: number, nonce = NONCE, extra: object = {}) => {
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(file(out, k.req, n, nonce), JSON.stringify({ n, ...k.body, ...extra }));
  };
  const watchOf = (out: string, k: (typeof KINDS)[number], handler: (r: Record<string, unknown>) => Promise<unknown>) =>
    buildWatch({ outDir: out, every: 3, onCommitted: async () => {}, [k.option]: handler } as unknown as Parameters<typeof buildWatch>[0]);

  for (const k of KINDS) {
    describe(k.kind, () => {
      it(`answers each ${k.req}-<nonce>-<n>.json in ${k.ans}-<nonce>-<n>.json, in order of n, one at a time`, async () => {
        const out = mkdtempSync(join(tmpdir(), "helper-watch-"));
        const seen: unknown[] = [];
        let release: () => void = () => {};
        const first = new Promise<void>((resolve) => (release = resolve));
        const watch = watchOf(out, k, async (r) => (seen.push(r), r.n === 1 && (await first), { ok: true, n: r.n }));
        write(out, k, 1);
        await settle(30);
        write(out, k, 3);
        write(out, k, 2);
        await settle(50);
        expect(seen).toHaveLength(1);
        release();
        await waitFor(file(out, k.ans, 3));
        await watch.stop();
        expect(seen).toEqual([1, 2, 3].map((n) => ({ nonce: NONCE, n, ...k.body })));
        expect(await waitFor(file(out, k.ans, 2))).toEqual({ ok: true, n: 2 });
      });

      it("never answers a request already there when the watch starts", async () => {
        const out = mkdtempSync(join(tmpdir(), "helper-watch-"));
        write(out, k, 1, "deadbeef");
        const watch = watchOf(out, k, async () => ({ ok: true }));
        write(out, k, 1);
        await waitFor(file(out, k.ans, 1));
        await settle(30);
        await watch.stop();
        expect(existsSync(file(out, k.ans, 1, "deadbeef"))).toBe(false);
      });

      it("skips a file that names another number than its own, is not JSON, or has a malformed body", async () => {
        const out = mkdtempSync(join(tmpdir(), "helper-watch-"));
        const seen: number[] = [];
        const watch = watchOf(out, k, async (r) => (seen.push(r.n as number), { ok: true }));
        mkdirSync(join(out, "checks"), { recursive: true });
        write(out, k, 1, NONCE, { n: 9 });
        writeFileSync(file(out, k.req, 2), "{ half");
        write(out, k, 3, NONCE, { slice: "three" });
        write(out, k, 4);
        await waitFor(file(out, k.ans, 4));
        await watch.stop();
        expect(seen).toEqual([4]);
        for (const n of [1, 2, 3]) expect(existsSync(file(out, k.ans, n))).toBe(false);
      });

      it(`answers past the cap of ${k.cap} itself, without calling the handler`, async () => {
        const out = mkdtempSync(join(tmpdir(), "helper-watch-"));
        const seen: number[] = [];
        const watch = watchOf(out, k, async (r) => (seen.push(r.n as number), { ok: true }));
        for (let n = 1; n <= k.cap + 2; n++) write(out, k, n);
        await waitFor(file(out, k.ans, k.cap + 2));
        await watch.stop();
        expect(seen).toHaveLength(k.cap);
        expect(await waitFor(file(out, k.ans, k.cap + 1))).toEqual(k.capped);
      });
    });
  }

  it("keeps the three queues apart: a slow helper request does not hold up a pick", async () => {
    const out = mkdtempSync(join(tmpdir(), "helper-watch-"));
    const never = new Promise<never>(() => {});
    const watch = buildWatch({ outDir: out, every: 3, onCommitted: async () => {}, onHelperRequest: () => never, onPickRequest: async (): Promise<PickAnswer> => ({ ok: false, retry: true }) });
    write(out, KINDS[0], 1);
    write(out, KINDS[1], 2);
    expect(await waitFor(file(out, "pick-answer", 2))).toEqual({ ok: false, retry: true });
    await watch.stop();
    expect(existsSync(file(out, "helper-answer", 1))).toBe(false);
  });

  it("types: a helper answer carries the handle, branch, base and locks", async () => {
    const out = mkdtempSync(join(tmpdir(), "helper-watch-"));
    const answer: HelperAnswer = { ok: true, handle: "h", branch: "luna-helper-3", base: SHA, locks: ["a.ts"] };
    const watch = buildWatch({ outDir: out, every: 3, onCommitted: async () => {}, onHelperRequest: async () => answer });
    write(out, KINDS[0], 1);
    expect(await waitFor(file(out, "helper-answer", 1))).toEqual(answer);
    await watch.stop();
  });
});

describe("writeMailboxFile", () => {
  it("copies a file's bytes into checks/ through a new temporary file", async () => {
    const out = mkdtempSync(join(tmpdir(), "mailbox-file-"));
    const from = join(mkdtempSync(join(tmpdir(), "mailbox-src-")), "pick.bundle");
    const bytes = Buffer.from([0, 1, 2, 255, 10, 13]);
    writeFileSync(from, bytes);
    await writeMailboxFile(out, "pick-1.bundle", from);
    expect(readFileSync(join(out, "checks", "pick-1.bundle"))).toEqual(bytes);
    expect(existsSync(join(out, "checks", ".pick-1.bundle.tmp"))).toBe(false);
  });

  it("replaces a link the container planted at the temporary or the final name, never following it", async () => {
    const out = mkdtempSync(join(tmpdir(), "mailbox-file-"));
    const elsewhere = join(mkdtempSync(join(tmpdir(), "mailbox-else-")), "target");
    writeFileSync(elsewhere, "untouched");
    mkdirSync(join(out, "checks"), { recursive: true });
    symlinkSync(elsewhere, join(out, "checks", ".pick-1.bundle.tmp"));
    symlinkSync(elsewhere, join(out, "checks", "pick-1.bundle"));
    const from = join(mkdtempSync(join(tmpdir(), "mailbox-src-")), "pick.bundle");
    writeFileSync(from, "bundle bytes");
    await writeMailboxFile(out, "pick-1.bundle", from);
    expect(readFileSync(elsewhere, "utf8")).toBe("untouched");
    expect(lstatSync(join(out, "checks", "pick-1.bundle")).isSymbolicLink()).toBe(false);
    expect(readFileSync(join(out, "checks", "pick-1.bundle"), "utf8")).toBe("bundle bytes");
  });

  it("refuses when checks/ is a link out of the run's folder", async () => {
    const out = mkdtempSync(join(tmpdir(), "mailbox-file-"));
    const outside = mkdtempSync(join(tmpdir(), "mailbox-outside-"));
    symlinkSync(outside, join(out, "checks"));
    const from = join(outside, "src");
    writeFileSync(from, "x");
    await expect(writeMailboxFile(out, "pick-1.bundle", from)).rejects.toThrow();
    expect(existsSync(join(outside, "pick-1.bundle"))).toBe(false);
  });

  it("writeMailbox replaces a container-planted link at helper-state-3.json instead of following it", async () => {
    const out = mkdtempSync(join(tmpdir(), "mailbox-state-"));
    const elsewhere = join(mkdtempSync(join(tmpdir(), "mailbox-else-")), "target");
    writeFileSync(elsewhere, "untouched");
    mkdirSync(join(out, "checks"), { recursive: true });
    symlinkSync(elsewhere, join(out, "checks", "helper-state-3.json"));
    await writeMailbox(out, "helper-state-3.json", JSON.stringify({ state: "running", attempt: 1 }));
    expect(readFileSync(elsewhere, "utf8")).toBe("untouched");
    expect(JSON.parse(readFileSync(join(out, "checks", "helper-state-3.json"), "utf8"))).toEqual({ state: "running", attempt: 1 });
  });
});

describe("the final scope check and the tests a person unlocked", () => {
  const nameStatus = [
    "M\tapps/lambdas/evaluation/src/app.test.ts",
    "M\tapps/lambdas/evaluation/src/__fixtures__/operations.ts",
    "M\tapps/lambdas/evaluation/src/other.test.ts",
    "D\tapps/api/src/routers/__test__/forms.assets.test.ts",
    "D\tapps/api/src/routers/__test__/kept.test.ts",
  ].join("\n");
  const diff = "diff --git a/apps/lambdas/evaluation/src/app.test.ts b/apps/lambdas/evaluation/src/app.test.ts\n--- a/apps/lambdas/evaluation/src/app.test.ts\n+++ b/apps/lambdas/evaluation/src/app.test.ts\n@@ -1 +1 @@\n-it('a')\n+it('b')";
  const scenarioTests = [{ scenario: "S1", file: "apps/lambdas/evaluation/src/app.test.ts" }, { scenario: "S2", file: "apps/lambdas/evaluation/src/other.test.ts" }];
  const protectedPaths = ["apps/lambdas/evaluation/src/app.test.ts", "apps/lambdas/evaluation/src/__fixtures__/operations.ts", "apps/lambdas/evaluation/src/other.test.ts"];

  it("lets an unlocked scenario test and a fixture beside it change, and an unlocked test file go, but keeps flagging everything else (DISC-53: every approved change failed the last check)", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const unlocked = ["apps/lambdas/evaluation/src/app.test.ts", "apps/api/src/routers/__test__/forms.assets.test.ts"];
    const c = checks(out, null, { planPresent: true, scenarioTests, protectedPaths, unlocked, planned: ["apps/lambdas/evaluation/src", "apps/api/src/routers"], git: { nameStatus: async () => nameStatus, diff: async () => diff } });
    const facts = await c.finalFacts([]);
    expect(facts.weakened).toEqual(["S2"]);
    expect(facts.removedTests).toEqual(["apps/api/src/routers/__test__/kept.test.ts"]);
  });

  it("needs no declaration for a file outside the plan that a person unlocked, and still needs one for any other", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const git = { nameStatus: async () => "M\tsrc/a.ts\nM\ttest/delivery.test.ts\nM\tsrc/extra.ts", diff: async () => "" };
    expect((await checks(out, null, { planPresent: true, git }).finalFacts([])).undeclared).toEqual(["test/delivery.test.ts", "src/extra.ts"]);
    expect((await checks(out, null, { planPresent: true, git, unlocked: ["test/delivery.test.ts"] }).finalFacts([])).undeclared).toEqual(["src/extra.ts"]);
  });

  it("flags them all with nothing unlocked", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true, scenarioTests, protectedPaths, planned: ["apps/lambdas/evaluation/src", "apps/api/src/routers"], git: { nameStatus: async () => nameStatus, diff: async () => diff } });
    const facts = await c.finalFacts([]);
    expect([...facts.weakened].sort()).toEqual(["S1", "S2", "file:apps/lambdas/evaluation/src/__fixtures__/operations.ts"]);
    expect([...facts.removedTests].sort()).toEqual(["apps/api/src/routers/__test__/forms.assets.test.ts", "apps/api/src/routers/__test__/kept.test.ts"]);
  });
});

describe("scenario tests as the last vetted head had them", () => {
  const file = "src/cart.test.ts";
  const scenarioTests = [{ scenario: "S1", file }];
  const edit = [`diff --git a/${file} b/${file}`, `--- a/${file}`, `+++ b/${file}`, "@@ -1,1 +1,1 @@", "-\texpect(runs[0].results).toEqual([])", "+\texpect(runs[0]?.results).toEqual([])"].join("\n");
  const over = { planPresent: true, scenarioTests, protectedPaths: [file], planned: ["src"] };
  /** The card's change since the tests commit holds the edit; `sinceVetted` is what changed after the vetted head. */
  const git = (sinceVetted: { names: string; diff: string }) => ({
    nameStatus: async (from: string) => (from === "vetted" ? sinceVetted.names : `M\t${file}`),
    diff: async (from: string) => (from === "vetted" ? sinceVetted.diff : edit),
  });

  it("are not weakened by this run when the vetted head (Verify, Evidence and the Ship review passed it) already held the edit", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    expect((await checks(out, null, { ...over, git: git({ names: "", diff: "" }) }).finalFacts([])).weakened).toEqual(["S1"]);
    expect((await checks(out, null, { ...over, vettedAt: "vetted", git: git({ names: "M\tsrc/cart.ts", diff: "" }) }).finalFacts([])).weakened).toEqual([]);
  });

  it("still are when this run changed them after the vetted head", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    expect((await checks(out, null, { ...over, vettedAt: "vetted", git: git({ names: `M\t${file}`, diff: edit }) }).finalFacts([])).weakened).toEqual(["S1"]);
  });

  it("excuse nothing when the vetted commit cannot be read, and never a scenario test removed", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const broken = { nameStatus: async (from: string) => { if (from === "vetted") throw new Error("bad object"); return `M\t${file}`; }, diff: async () => edit };
    expect((await checks(out, null, { ...over, vettedAt: "vetted", git: broken }).finalFacts([])).weakened).toEqual(["S1"]);
    const removed = { nameStatus: async (from: string) => (from === "vetted" ? "" : `D\t${file}`), diff: async () => "" };
    expect((await checks(out, null, { ...over, vettedAt: "vetted", git: removed }).finalFacts([])).weakened).toContain("S1");
  });
});

describe("the final scope check and a scenario test the formatter changed", () => {
  const file = "apps/lambdas/evaluation/src/ui.contract.test.ts";
  const scenarioTests = [{ scenario: "S27", file }];
  const reformat = [
    `diff --git a/${file} b/${file}`, `--- a/${file}`, `+++ b/${file}`, "@@ -65,1 +65,8 @@",
    "-\t\tconst bad = clientFor('admin', () => new Response(JSON.stringify({ unexpected: true }), { status: 200, headers: { 'content-type': 'application/json' } }))",
    "+\t\tconst bad = clientFor(",
    "+\t\t\t'admin',",
    "+\t\t\t() =>",
    "+\t\t\t\tnew Response(JSON.stringify({ unexpected: true }), {",
    "+\t\t\t\t\tstatus: 200,",
    "+\t\t\t\t\theaders: { 'content-type': 'application/json' },",
    "+\t\t\t\t}),",
    "+\t\t)",
  ].join("\n");
  const weaken = [`diff --git a/${file} b/${file}`, `--- a/${file}`, `+++ b/${file}`, "@@ -66,1 +66,1 @@", "-\t\tawait expect(bad.forms.search(ORG, {})).rejects.toThrow()", "+\t\tawait expect(bad.forms.search(ORG, {})).resolves.toBeDefined()"].join("\n");

  it("does not count a change the formatter made (whitespace, line breaks, trailing commas) as a weakened test (DISC-53: Biome reformatted S27)", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true, scenarioTests, protectedPaths: [file], planned: ["apps/lambdas/evaluation/src"], git: { nameStatus: async () => `M\t${file}`, diff: async () => reformat } });
    expect((await c.finalFacts([])).weakened).toEqual([]);
  });

  it("still counts a change to what the test asserts", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true, scenarioTests, protectedPaths: [file], planned: ["apps/lambdas/evaluation/src"], git: { nameStatus: async () => `M\t${file}`, diff: async () => weaken } });
    expect((await c.finalFacts([])).weakened).toEqual(["S27"]);
  });
});

describe("the final scope check and a scenario test whose edit leaves every assertion as it was", () => {
  const file = "pkg/src/coverage.test.ts";
  const scenarioTests = [{ scenario: "S4", file }];
  const movePath = [`diff --git a/${file} b/${file}`, `--- a/${file}`, `+++ b/${file}`, "@@ -9,1 +9,1 @@", "-const config = readFileSync(join(repo, 'pkg/vitest.config.ts'), 'utf8')", "+const config = readFileSync(join(repo, 'pkg/vitest.gate.config.ts'), 'utf8')"].join("\n");
  const addCase = [`diff --git a/${file} b/${file}`, `--- a/${file}`, `+++ b/${file}`, "@@ -20,0 +20,3 @@", "+it('passes anyway', () => {", "+  expect(true).toBe(true)", "+})"].join("\n");

  it("lets it through without a test change and names it for the review: no assertion or test case changed", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true, scenarioTests, protectedPaths: [file], planned: ["pkg/src"], git: { nameStatus: async () => `M\t${file}`, diff: async () => movePath } });
    const facts = await c.finalFacts([]);
    expect(facts.weakened).toEqual([]);
    expect(facts.adjusted).toEqual([file]);
  });

  it("still stops a new case in it, which a person approves as a test change", async () => {
    const out = mkdtempSync(join(tmpdir(), "build-checks-"));
    const c = checks(out, null, { planPresent: true, scenarioTests, protectedPaths: [file], planned: ["pkg/src"], git: { nameStatus: async () => `M\t${file}`, diff: async () => addCase } });
    expect((await c.finalFacts([])).weakened).toEqual(["S4"]);
  });
});

describe("the run slot mailbox", () => {
  const NONCE = "5e6f7a8b";
  const file = (out: string, name: string) => join(out, "checks", name);
  const put = (out: string, name: string, body: object) => {
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(file(out, name), JSON.stringify(body));
  };
  const granted: SlotAnswer = { ok: true, waitedMs: 0 };

  it("answers a slot-request with the handler's answer, and removes the request it consumed", async () => {
    const out = mkdtempSync(join(tmpdir(), "slot-watch-"));
    const seen: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onSlotRequest: async (r) => (seen.push(r), granted), onSlotRelease: async () => {} });
    put(out, `slot-request-${NONCE}-1.json`, { n: 1, intent: "test" });
    expect(await waitFor(file(out, `slot-answer-${NONCE}-1.json`))).toEqual(granted);
    await watch.stop();
    expect(seen).toEqual([{ nonce: NONCE, n: 1, intent: "test" }]);
    expect(existsSync(file(out, `slot-request-${NONCE}-1.json`))).toBe(false);
  });

  it("hands a release to its handler while an earlier request still waits for its slot: a release never waits behind a grant", async () => {
    const out = mkdtempSync(join(tmpdir(), "slot-watch-"));
    const released: number[] = [];
    let open: () => void = () => {};
    const gate = new Promise<void>((resolve) => (open = resolve));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onSlotRequest: async () => (await gate, granted), onSlotRelease: async (r) => void released.push(r.n) });
    put(out, `slot-request-${NONCE}-1.json`, { n: 1, intent: "test" });
    await settle(30);
    put(out, `slot-release-${NONCE}-1.json`, { n: 1 });
    await settle(60);
    expect(released).toEqual([1]);
    open();
    await watch.stop();
  });

  it("is not held up by a slow slice hand-in: the tick that awaits it is another chain", async () => {
    const out = mkdtempSync(join(tmpdir(), "slot-watch-"));
    writeFileSync(join(out, "ledger.json"), ledger([{ id: 1, status: "committed", commit: "abc" }]));
    let open: () => void = () => {};
    const gate = new Promise<void>((resolve) => (open = resolve));
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: () => gate, onSlotRequest: async () => granted, onSlotRelease: async () => {} });
    await settle(20);
    put(out, `slot-request-${NONCE}-1.json`, { n: 1, intent: "build" });
    expect(await waitFor(file(out, `slot-answer-${NONCE}-1.json`))).toEqual(granted);
    open();
    await watch.stop();
  });

  it("never answers a request an earlier container left, and skips a malformed one", async () => {
    const out = mkdtempSync(join(tmpdir(), "slot-watch-"));
    put(out, `slot-request-${NONCE}-1.json`, { n: 1, intent: "test" });
    const seen: number[] = [];
    const watch = buildWatch({ outDir: out, every: 5, onCommitted: async () => {}, onSlotRequest: async (r) => (seen.push(r.n), granted), onSlotRelease: async () => {} });
    put(out, `slot-request-${NONCE}-2.json`, { n: 7, intent: "test" });
    put(out, `slot-request-${NONCE}-3.json`, { n: 3, intent: { not: "a string" } });
    put(out, `slot-request-${NONCE}-4.json`, { n: 4, intent: "package" });
    await waitFor(file(out, `slot-answer-${NONCE}-4.json`));
    await watch.stop();
    expect(seen).toEqual([4]);
    expect(existsSync(file(out, `slot-answer-${NONCE}-1.json`))).toBe(false);
  });

  it("answers past the cap with a refusal of its own, which the factory reads as 'run as today'", async () => {
    const out = mkdtempSync(join(tmpdir(), "slot-watch-"));
    const seen: number[] = [];
    const watch = buildWatch({ outDir: out, every: 2, onCommitted: async () => {}, onSlotRequest: async (r) => (seen.push(r.n), granted), onSlotRelease: async () => {} });
    for (let n = 1; n <= MAX_SLOT_REQUESTS + 1; n++) put(out, `slot-request-${NONCE}-${n}.json`, { n, intent: "test" });
    // The factory removes an answer once it has read it; so does this.
    let answered = 0;
    let refused = 0;
    for (let i = 0; i < 2000 && answered < MAX_SLOT_REQUESTS + 1; i++) {
      for (const name of readdirSync(join(out, "checks")).filter((n) => n.startsWith("slot-answer-"))) {
        if (JSON.parse(readFileSync(file(out, name), "utf8")).ok === false) refused += 1;
        rmSync(file(out, name), { force: true });
        answered += 1;
      }
      await settle(20);
    }
    await watch.stop();
    expect(seen).toHaveLength(MAX_SLOT_REQUESTS);
    expect(refused).toBe(1);
  }, 60_000);
});

describe("the guard mailbox", () => {
  const NONCE = "9c8d7e6f";
  const finding = { id: "luna.env.dump", severity: "medium", title: "dumps the environment" };
  const file = (dir: string, name: string) => join(dir, name);
  const put = (out: string, name: string, body: object) => {
    mkdirSync(join(out, "checks"), { recursive: true });
    writeFileSync(join(out, "checks", name), JSON.stringify(body));
  };
  const ask = (n: number, over: object = {}) => ({ nonce: NONCE, n, tool: "Bash", args: "env", findings: [finding], ...over });
  const dirs = () => ({ out: mkdtempSync(join(tmpdir(), "guard-watch-")), answers: join(mkdtempSync(join(tmpdir(), "guard-answers-")), "answers") });

  it("answers a guard request in the answer folder, never in checks/, within a second", async () => {
    const { out, answers } = dirs();
    const seen: unknown[] = [];
    const watch = buildWatch({ outDir: out, every: 2_000, onCommitted: async () => {}, guardAnswers: answers, onGuardRequest: async (r) => (seen.push(r), { verdict: "allow", reason: "Allowed by the judge." }) });
    put(out, `guard-request-${NONCE}-1.json`, ask(1));
    const started = Date.now();
    expect(await waitFor(file(answers, `guard-answer-${NONCE}-1.json`))).toEqual({ verdict: "allow", reason: "Allowed by the judge.", requestHash: createHash("sha256").update(guardRequestCanon(ask(1) as never)).digest("hex") });
    expect(Date.now() - started).toBeLessThan(1_000);
    await watch.stop();
    expect(seen).toEqual([ask(1)]);
    expect(existsSync(join(out, "checks", `guard-answer-${NONCE}-1.json`))).toBe(false);
  });

  it("never answers a request that was there when the watch started, and skips a malformed or mismatched one", async () => {
    const { out, answers } = dirs();
    put(out, `guard-request-${NONCE}-1.json`, ask(1));
    const seen: number[] = [];
    const watch = buildWatch({ outDir: out, every: 2_000, onCommitted: async () => {}, guardAnswers: answers, onGuardRequest: async (r) => (seen.push(r.n), { verdict: "allow", reason: "ok" }) });
    put(out, `guard-request-${NONCE}-2.json`, ask(7));
    put(out, `guard-request-${NONCE}-3.json`, ask(3, { nonce: "00000000" }));
    put(out, `guard-request-${NONCE}-4.json`, ask(4, { findings: "no" }));
    put(out, `guard-request-${NONCE}-5.json`, ask(5));
    await waitFor(file(answers, `guard-answer-${NONCE}-5.json`));
    await watch.stop();
    expect(seen).toEqual([5]);
    expect(existsSync(file(answers, `guard-answer-${NONCE}-1.json`))).toBe(false);
  });

  it("answers past the cap with a block of its own", async () => {
    const { out, answers } = dirs();
    const seen: number[] = [];
    const watch = buildWatch({ outDir: out, every: 2, onCommitted: async () => {}, guardAnswers: answers, onGuardRequest: async (r) => (seen.push(r.n), { verdict: "allow", reason: "ok" }) });
    for (let n = 1; n <= MAX_GUARD_REQUESTS + 1; n++) put(out, `guard-request-${NONCE}-${n}.json`, ask(n));
    const last = file(answers, `guard-answer-${NONCE}-${MAX_GUARD_REQUESTS + 1}.json`);
    expect(await waitFor(last)).toMatchObject({ verdict: "block", reason: "the judge declined this call", requestHash: expect.stringMatching(/^[0-9a-f]{64}$/) });
    await watch.stop();
    expect(seen).toHaveLength(MAX_GUARD_REQUESTS);
  }, 20_000);

  it("calls onGuardBlock once for a block notice that is new, and ignores one an earlier container left", async () => {
    const { out } = dirs();
    put(out, `guard-block-${NONCE}-1.json`, { n: 1 });
    const notices: Array<{ nonce: string; n: number }> = [];
    const watch = buildWatch({ outDir: out, every: 2_000, onCommitted: async () => {}, onGuardBlock: (notice) => void notices.push(notice) });
    put(out, `guard-block-${NONCE}-2.json`, { n: 2 });
    for (let i = 0; i < 100 && notices.length === 0; i++) await settle(10);
    await settle(300);
    await watch.stop();
    expect(notices).toEqual([{ nonce: NONCE, n: 2 }]);
  });

  it("reads the notice on the fast beat, whatever the stage's beat is", async () => {
    const { out } = dirs();
    let at = 0;
    const watch = buildWatch({ outDir: out, every: 5_000, onCommitted: async () => {}, onGuardBlock: () => void (at = Date.now()) });
    const wrote = Date.now();
    put(out, `guard-block-${NONCE}-1.json`, {});
    for (let i = 0; i < 100 && at === 0; i++) await settle(10);
    await watch.stop();
    expect(at).toBeGreaterThan(0);
    expect(at - wrote).toBeLessThan(1_000);
  });
});
