import { describe, expect, it } from "vitest";

import { NO_PROGRESS } from "@domain/build/build-progress.ts";
import { AUTO_LINE_SUGGESTION_MAX, STOPS, autoAnswerRecord, autoPlan, cleanReason, explainGate, machineAnswers, stopKindOf, stopSignature, suggestionOf, type StopFacts } from "../gate-auto.ts";

const facts = (over: Partial<StopFacts> = {}): StopFacts => ({ reason: "something stopped", resumeTo: "implementing", route: "feature", requested: {}, ...over });
const CONFIG = { afterMinutes: 5, max: 2, cardMax: 10 };
const OPENED = new Date("2026-12-01T10:00:00.000Z");
const plan = (over: Partial<Parameters<typeof autoPlan>[0]> = {}) => autoPlan({ facts: facts({ escalation: "loop_guard" }), openedAt: OPENED, config: CONFIG, sameStop: 0, onCard: 0, held: false, ...over });

describe("files outside the plan", () => {
  it("are never answered with an undo of what was on the branch before the run", () => {
    expect(STOPS.undeclared_scope.suggest).toContain("Do not revert changes that were on the branch before this run");
    expect(STOPS.undeclared_scope.suggest).not.toContain("back as it is on the base branch");
  });
});

describe("a run the loop guard stopped", () => {
  const stopped = facts({ escalation: "too_complex", resumeTo: "implementing", reason: "the loop guard stopped the run: repeat, the same failure 5 times over 62 calls" });

  it("is a stop of its own, not a card too big for its engine, and the machine runs it again with what to do differently", () => {
    expect(stopKindOf(stopped)).toBe("loop_guard");
    expect(plan({ facts: stopped })).toMatchObject({ auto: { action: "suggestion", attempt: 1, of: 2 } });
    expect(plan({ facts: stopped, sameStop: 2 })).toMatchObject({ autoOff: expect.any(String) });
  });

  it("leaves a spent budget and a real too_complex to a person", () => {
    expect(stopKindOf({ ...stopped, requested: { budgetSpent: true } })).toBe("budget");
    expect(stopKindOf(facts({ escalation: "too_complex", resumeTo: "implementing", reason: "the slice is too big" }))).toBe("too_complex");
  });
});

describe("a run that made no progress", () => {
  const stalled = facts({ resumeTo: "implementing", reason: `${NO_PROGRESS}: nothing turned red in 45 minutes of work`, requested: { options: ["run Build again, and take another way to it"], fault: "unknown", failing: "FAIL cart.test.ts", tried: ["ran the suite 4 times"] } });

  it("is a stop of its own that the machine answers with its suggestion, like the loop guard's", () => {
    expect(stopKindOf(stalled)).toBe("no_progress");
    expect(stopKindOf({ ...stalled, escalation: "too_complex" })).toBe("no_progress");
    expect(plan({ facts: stalled })).toMatchObject({ auto: { action: "suggestion", attempt: 1, of: 2 } });
    expect(plan({ facts: stalled, sameStop: 2 })).toMatchObject({ autoOff: expect.any(String) });
  });

  it("carries the escalation contract's fields into the gate", () => {
    expect(explainGate(stalled)).toMatchObject({ reason: expect.stringContaining(NO_PROGRESS), options: ["run Build again, and take another way to it"], fault: "unknown", failing: "FAIL cart.test.ts", tried: ["ran the suite 4 times"] });
  });

  it("falls back on the table's suggestion when the stop gave none", () => {
    expect(suggestionOf({ ...stalled, requested: {} })).toBe(STOPS.no_progress.suggest);
  });
});

describe("a spent budget is never answered by the machine", () => {
  const spent = facts({ escalation: "budget", resumeTo: "triage", reason: "budget: task spent $100.00 of $100.00" });

  it("is a person's, whatever the clock and the counts say", () => {
    expect(stopKindOf(spent)).toBe("budget");
    expect(plan({ facts: spent })).toMatchObject({ autoOff: expect.stringMatching(/budget/) });
    expect(plan({ facts: spent, config: { afterMinutes: 1, max: 99, cardMax: 99 } })).not.toHaveProperty("auto");
    expect(plan({ facts: facts({ reason: "budget: task spent $9.00 of $5.00" }) })).toHaveProperty("autoOff");
  });
});

describe("the Ship stops the machine may answer: only an unsure reading of a review comment", () => {
  const unsure = (over: Partial<StopFacts> = {}) => facts({ resumeTo: "awaiting_ship", requested: { unsureDecision: true, options: ["go on as the machine read it: treat it as a change request and fix it"] }, ...over });

  it("is a kind of its own, only where the card resumes at the watch and the stage said it was an unsure reading", () => {
    expect(stopKindOf(unsure())).toBe("ship_unsure");
    expect(stopKindOf(facts({ resumeTo: "awaiting_ship", requested: { unsureDecision: true } }))).toBe("ship_unsure");
    // The flag means nothing at the merge, or in another stage, or on a PR task.
    expect(stopKindOf(unsure({ resumeTo: "shipping" }))).toBe("ship");
    expect(stopKindOf(unsure({ resumeTo: "implementing" }))).toBe("other");
    expect(stopKindOf(unsure({ route: "review" }))).toBe("pr_route");
  });

  it("lets the machine run the watch again after a failure that left an item unread, but not when the sandbox image is gone", () => {
    const again = (step: string) => facts({ resumeTo: "awaiting_ship", escalation: "env_broken", requested: { watchRetry: true, step, options: ["run the watch again: what was not read is read again"] } });
    expect(stopKindOf(again("github"))).toBe("env_broken");
    expect(plan({ facts: again("github") })).toMatchObject({ auto: { attempt: 1, of: 2 } });
    expect(plan({ facts: again("pack") })).toMatchObject({ auto: { attempt: 1, of: 2 } });
    // A missing image is not fixed by running again: a person rebuilds it.
    expect(plan({ facts: again("runtime") })).toMatchObject({ autoOff: expect.any(String) });
    // The flag means nothing at the merge, and an environment stop of the watch without it stays a person's.
    expect(stopKindOf({ ...again("github"), resumeTo: "shipping" })).toBe("ship");
    expect(stopKindOf(facts({ resumeTo: "awaiting_ship", escalation: "env_broken", requested: { step: "github" } }))).toBe("ship");
  });

  it("is answered by the machine with the stop's own first option, after the usual wait", () => {
    const decided = plan({ facts: unsure() });
    expect(decided).toMatchObject({ auto: { action: "suggestion", attempt: 1, of: 2 } });
    expect(suggestionOf(unsure())).toMatch(/go on as the machine read it/);
  });

  it("is bounded like every automatic answer: the same stop twice, or ten on a card, and a person answers", () => {
    expect(plan({ facts: unsure(), sameStop: 2 })).toHaveProperty("autoOff");
    expect(plan({ facts: unsure(), onCard: 10 })).toHaveProperty("autoOff");
  });

  it("still leaves every other Ship stop to a person: the merge, readiness, a release question, a stop with no flag", () => {
    for (const f of [
      facts({ reason: "ship failed", resumeTo: "shipping" }),
      facts({ resumeTo: "awaiting_ship", reason: "no owner of src/a.ts approved (@team)", requested: { options: ["ask the owner"] } }),
      facts({ resumeTo: "awaiting_ship", escalation: "env_broken", requested: { options: ["run the watch again"] } }),
      facts({ resumeTo: "awaiting_ship", escalation: "plan_wrong", requested: { options: ["x"] } }),
      facts({ resumeTo: "awaiting_ship", reason: "a review comment needs a person", requested: { options: ["answer by hand"] } }),
    ]) {
      expect(plan({ facts: f }), f.reason).toHaveProperty("autoOff");
    }
  });

  it("an ordinary Ship stop never gets the machine's own answer: the readiness stop and the merge stay a person's", () => {
    const stop = (extra: Record<string, unknown>) => stopKindOf({ reason: "a stop", resumeTo: "awaiting_ship", route: "feature", requested: { options: ["x"], ...extra } });
    expect(STOPS[stop({})].auto).toBeNull();
    expect(STOPS[stop({ gate: "ship_approval" })].auto).toBeNull();
    expect(STOPS[stopKindOf({ reason: "ship failed", resumeTo: "shipping", route: "feature", requested: { unsureDecision: true } })].auto).toBeNull();
  });
});

describe("the kind of a stop", () => {
  it("is the typed escalation when there is one", () => {
    expect(stopKindOf(facts({ escalation: "merge_conflict" }))).toBe("merge_conflict");
    expect(stopKindOf(facts({ escalation: "env_broken" }))).toBe("env_broken");
    expect(stopKindOf(facts({ escalation: "undeclared_scope" }))).toBe("undeclared_scope");
  });

  it("is a spent budget by its own typed kind, with no pattern in the reason to match", () => {
    expect(stopKindOf(facts({ escalation: "budget", reason: "Build has no time left" }))).toBe("budget");
  });

  it("is a spent budget whatever label it carries: Build's budget has been called too_complex", () => {
    expect(stopKindOf(facts({ escalation: "too_complex", requested: { budget: { spent: "minutes" } } }))).toBe("budget");
    expect(stopKindOf(facts({ reason: "budget: task spent $12.00 of $10.00" }))).toBe("budget");
    expect(stopKindOf(facts({ requested: { budgetSpent: true } }))).toBe("budget");
  });

  it("reads the machine's own sentences when no type was given", () => {
    expect(stopKindOf(facts({ reason: "implementer used all 6 runs" }))).toBe("run_cap");
    expect(stopKindOf(facts({ reason: "verify failed 3 times: checks (lint)" }))).toBe("loop_cap");
    expect(stopKindOf(facts({ reason: "the same findings came back after 2 rounds of Build" }))).toBe("loop_cap");
    expect(stopKindOf(facts({ reason: "stuck: implementing failed the same way 3 times: x" }))).toBe("loop_cap");
    expect(stopKindOf(facts({ reason: "aborted" }))).toBe("aborted");
    expect(stopKindOf(facts({ reason: "stopped" }))).toBe("stopped");
    expect(stopKindOf(facts({ reason: "stage loop crashed: pool timeout" }))).toBe("crash");
    expect(stopKindOf(facts({ reason: "deliver failed", resumeTo: "delivering" }))).toBe("stage_failed");
    expect(stopKindOf(facts({ reason: "the agent asked a question" }))).toBe("other");
  });

  it("is Ship when the card resumes at the merge or the watch, and a PR task when the route is not the feature's", () => {
    expect(stopKindOf(facts({ reason: "ship failed", resumeTo: "shipping" }))).toBe("ship");
    expect(stopKindOf(facts({ escalation: "env_broken", resumeTo: "awaiting_ship" }))).toBe("ship");
    expect(stopKindOf(facts({ escalation: "env_broken", route: "ci_fix" }))).toBe("pr_route");
    expect(stopKindOf(facts({ reason: "posting the verdict failed", route: "review", resumeTo: "shipping" }))).toBe("pr_route");
  });
});

describe("the one table of stops", () => {
  it("leaves a merge conflict to a person, and names no base branch in a suggestion", () => {
    expect(STOPS.merge_conflict.auto).toBeNull();
    expect(plan({ facts: facts({ escalation: "merge_conflict" }) })).toEqual({ autoOff: expect.stringContaining("a person merges them") });
    expect(Object.values(STOPS).map((s) => s.suggest).join(" ")).not.toMatch(/base branch/i);
  });

  it("has a kind for every stop and says, for each, whether the machine may answer", () => {
    const answers = Object.entries(STOPS).filter(([, stop]) => stop.auto !== null).map(([kind]) => kind).sort();
    expect(answers).toEqual(["crash", "env_broken", "flaky_tests", "loop_guard", "no_progress", "other", "ship_unsure", "stage_failed", "undeclared_scope"]);
  });

  it("keeps for people everything an approve grants: a budget, a plan, a design, more Build runs, a fresh loop, a merge, someone else's PR", () => {
    for (const kind of ["budget", "design_budget", "guard_blocked", "plan_wrong", "run_cap", "loop_cap", "too_complex", "head_moved", "ship", "pr_route", "aborted", "stopped"] as const) {
      expect(STOPS[kind].auto, kind).toBeNull();
      expect(STOPS[kind].person, kind).toMatch(/\S/);
    }
  });

  it("names a guard_blocked stop as its own kind, and never answers it by itself", () => {
    expect(stopKindOf(facts({ escalation: "guard_blocked", reason: "The stage guard blocked 1 tool call(s)." }))).toBe("guard_blocked");
    expect(plan({ facts: facts({ escalation: "guard_blocked", reason: "The stage guard blocked 1 tool call(s)." }) })).toEqual({ autoOff: expect.stringContaining("guard") });
  });

  it("gives every machine-answerable stop an instruction the next run can act on", () => {
    for (const [kind, stop] of Object.entries(STOPS)) if (stop.auto !== null) expect(stop.suggest.length, kind).toBeGreaterThan(10);
  });
});

describe("a stop's signature", () => {
  it("is the kind, the step and the reason", () => {
    expect(stopSignature(facts({ escalation: "env_broken", reason: "install failed", requested: { step: "install" } }))).toBe("env_broken|install|install failed");
  });

  it("is the same when only the volatile parts differ: numbers, hashes, timestamps, run ids, temporary paths", () => {
    const a = stopSignature(facts({ escalation: "merge_conflict", reason: "Rebasing (3/24) at 9150cd28aa onto 2026-11-27T13:39:00Z in /tmp/hardness-run-1a2b3c4d/work failed after 45 s" }));
    const b = stopSignature(facts({ escalation: "merge_conflict", reason: "Rebasing (7/31) at 658d1d02bb onto 2026-11-30T19:51:12.345Z in /tmp/hardness-run-9f8e7d6c/work failed after 112 s" }));
    expect(a).toBe(b);
  });

  it("differs for another kind, another step or another reason", () => {
    const base = facts({ escalation: "env_broken", reason: "install failed", requested: { step: "install" } });
    expect(stopSignature({ ...base, escalation: "other" })).not.toBe(stopSignature(base));
    expect(stopSignature({ ...base, requested: { step: "secrets" } })).not.toBe(stopSignature(base));
    expect(stopSignature({ ...base, reason: "the seccomp filter is missing" })).not.toBe(stopSignature(base));
  });

  it("falls back to the stage the card resumes at when the stop names no step", () => {
    expect(stopSignature(facts({ reason: "x", resumeTo: "verifying" }))).toBe("other|verifying|x");
  });
});

describe("whether and when the machine answers", () => {
  it("answers once the wait is over, counted from when the gate opened, with the ceiling and which answer this is", () => {
    expect(plan()).toEqual({ auto: { at: "2026-12-01T10:05:00.000Z", action: "suggestion", attempt: 1, of: 2, suggestion: STOPS.loop_guard.suggest } });
    expect(plan({ sameStop: 1 })).toMatchObject({ auto: { attempt: 2, of: 2 } });
  });

  it("runs the stage again when it has nothing to suggest, and applies the suggestion when the stop gave one", () => {
    expect(plan({ facts: facts({ escalation: "env_broken", requested: { step: "install", reason: "fetch failed" } }) })).toMatchObject({ auto: { action: "retry" } });
    expect(plan({ facts: facts({ escalation: "env_broken", requested: { step: "install", options: ["run the install again"], logTail: "fetch failed" } }) })).toMatchObject({ auto: { action: "suggestion" } });
  });

  it("marks a held gate held, with its time", () => {
    expect(plan({ held: true })).toMatchObject({ auto: { held: true, at: "2026-12-01T10:05:00.000Z" } });
  });

  it("is off when luna.yaml says 0", () => {
    expect(plan({ config: { ...CONFIG, afterMinutes: 0 } })).toEqual({ autoOff: "automatic answers are off (gates.escalated.auto_after_minutes: 0)" });
  });

  it("waits for a person once the same stop was answered twice, and once the card was answered ten times", () => {
    expect(plan({ sameStop: 2 })).toEqual({ autoOff: "answered twice by itself, the same stop came back" });
    expect(plan({ onCard: 10 })).toEqual({ autoOff: "answered 10 times by itself on this card, the most it may" });
    expect(plan({ config: { ...CONFIG, max: 1 }, sameStop: 1 })).toEqual({ autoOff: "answered once by itself, the same stop came back" });
    expect(plan({ config: { ...CONFIG, max: 0 } })).toMatchObject({ autoOff: expect.stringMatching(/gates\.escalated\.auto_max/) });
  });

  it.each([
    ["a budget", facts({ escalation: "too_complex", requested: { budget: { spent: "minutes" } } }), /budget/],
    ["a design budget", facts({ escalation: "design_budget" }), /design/],
    ["a plan found wrong", facts({ escalation: "plan_wrong" }), /plan/],
    ["the Build runs a card gets", facts({ reason: "implementer used all 6 runs" }), /runs/],
    ["a loop that failed three times", facts({ reason: "ci failed 3 times: ci (x)" }), /loop|failed/],
    ["a card too big for its engine", facts({ escalation: "too_complex" }), /big|engine|split/],
    ["the merge", facts({ reason: "ship failed", resumeTo: "shipping" }), /merge|Ship/],
    ["a PR task", facts({ escalation: "env_broken", route: "review" }), /pull request/],
    ["what a person stopped", facts({ reason: "aborted" }), /stopped|aborted/],
  ])("never answers %s: it says why in a few words", (_what, f, why) => {
    const decided = plan({ facts: f });
    expect(decided).toHaveProperty("autoOff");
    expect((decided as { autoOff: string }).autoOff).toMatch(why);
    expect((decided as { autoOff: string }).autoOff.length).toBeLessThan(120);
  });

  it("never answers an environment stop that waiting cannot fix: a credential, a runtime, an install a lockfile broke", () => {
    for (const step of ["secrets", "seccomp", "runtime", "network", "checks"]) {
      expect(plan({ facts: facts({ escalation: "env_broken", requested: { step, reason: "x" } }) }), step).toHaveProperty("autoOff");
    }
    expect(plan({ facts: facts({ escalation: "env_broken", requested: { step: "install", reason: "install failed", logTail: "YN0028 lockfile would have been modified" } }) })).toHaveProperty("autoOff");
  });

  it("never answers a scope stop that says a check was switched off: that is a person's", () => {
    expect(plan({ facts: facts({ escalation: "undeclared_scope", reason: "test or check switched off in place (lint config)" }) })).toHaveProperty("autoOff");
    expect(plan({ facts: facts({ escalation: "undeclared_scope", reason: "files outside the plan: a.ts, b.ts" }) })).toHaveProperty("auto");
  });
});

describe("cleaning a reason", () => {
  it("drops git's progress lines, ANSI colours and carriage returns, and keeps the sentence", () => {
    const raw = "Rebasing (1/24)\rRebasing (2/24)\rRebasing (24/24)\r\u001b[31mCONFLICT (content): Merge conflict in src/a.ts\u001b[0m\nAuto-merging src/b.ts";
    expect(cleanReason(raw)).toBe("CONFLICT (content): Merge conflict in src/a.ts Auto-merging src/b.ts");
  });

  it("caps a long paragraph at a sentence-sized length", () => {
    const long = `${"The agent explained at length what it found. ".repeat(40)}`;
    const clean = cleanReason(long);
    expect(clean.length).toBeLessThanOrEqual(400);
    expect(clean.endsWith("...")).toBe(true);
  });
});

describe("a gate that explains itself", () => {
  it("fills the contract's fields: a plain reason, the machine's suggestion first, whose fault it is", () => {
    const out = explainGate(facts({ escalation: "merge_conflict", reason: "Rebasing (1/3)\rRebasing (2/3)\rmerge failed", requested: { conflicts: ["src/a.ts", "src/b.ts"] } }));
    expect(out.reason).toBe("merge failed");
    // A merge conflict is the ui-designer's against the implementer's: only a person merges them, so the gate offers no machine option.
    expect(out.options).toEqual([]);
    expect(out.fault).toBe("change");
  });

  it("says which files conflict when all the text it was given is git's progress", () => {
    const out = explainGate(facts({ escalation: "merge_conflict", reason: "Rebasing (1/24)\rRebasing (2/24)\rRebasing (24/24)", requested: { conflicts: ["src/a.ts", "src/b.ts"] } }));
    expect(out.reason).toContain("src/a.ts");
    expect(out.reason).toContain("src/b.ts");
    expect(out.reason).not.toContain("Rebasing");
  });

  it("keeps what the stop gave: its own options, fault, failing line and what was tried", () => {
    const out = explainGate(facts({ escalation: "env_broken", reason: "install failed", requested: { options: ["run the install again"], fault: "harness", failing: "fetch failed", tried: ["installed twice, 30 s apart"] } }));
    expect(out).toMatchObject({ options: ["run the install again"], fault: "harness", failing: "fetch failed", tried: ["installed twice, 30 s apart"] });
  });

  it("fills the table's suggestion where a machine-answerable stop gave none, so no such gate reaches the board without one", () => {
    expect(explainGate(facts({ escalation: "flaky_tests", reason: "the same test failed once" })).options?.[0]).toBe(STOPS.flaky_tests.suggest);
    expect(explainGate(facts({ reason: "the agent stopped" })).options?.[0]).toBe(STOPS.other.suggest);
  });

  it("words the flaky-test suggestion for any stage: no slices and no answer kind that only implementing has (MD-003)", () => {
    expect(STOPS.flaky_tests.suggest).not.toMatch(/slice|test_change/);
  });

  it("leaves options empty where only a person can help, and never invents a suggestion there", () => {
    expect(explainGate(facts({ escalation: "design_budget", reason: "the design budget is spent" })).options ?? []).toEqual([]);
    expect(explainGate(facts({ reason: "budget: task spent $12.00 of $10.00" })).options ?? []).toEqual([]);
  });

  it("takes the failing line from the stop, else from the last failure the loop kept", () => {
    expect(explainGate(facts({ reason: "verify failed 3 times", requested: { failures: [{ kind: "checks", line: "a.test.ts: expected 1 to be 2" }, { kind: "checks", line: "b.test.ts: boom" }] } })).failing).toBe("b.test.ts: boom");
  });
});

describe("a stop the machine itself caused", () => {
  const revert = facts({ escalation: "other", reason: "could not revert verifying's tests a4dfad45: git failed: nothing to commit, working tree clean" });

  it("is the harness's fault and is answered at once, not after the wait", () => {
    expect(explainGate(revert).fault).toBe("harness");
    const planned = plan({ facts: { ...revert, requested: explainGate(revert) } });
    expect(planned).toMatchObject({ auto: { at: OPENED.toISOString(), attempt: 1 } });
  });

  it("goes to a person when it comes back after that one retry", () => {
    const planned = plan({ facts: { ...revert, requested: explainGate(revert) }, sameStop: 1 });
    expect(planned).toMatchObject({ autoOff: expect.stringMatching(/came back/) });
  });

  it("keeps a stage's own fault when it names one", () => {
    expect(explainGate(facts({ reason: "could not revert verifying's tests x", requested: { fault: "change" } })).fault).toBe("change");
  });
});

describe("a suggestion that repeats what already failed", () => {
  it("is not given again: a re-run after the re-runs stayed red takes the next option", () => {
    const stuck = facts({ escalation: "flaky_tests", reason: "a flaky failure", requested: { tried: ["re-ran the failed jobs 2 times, still red"], options: ["re-run the failed jobs once more and watch CI again", "fix or quarantine the failing test, then approve"] } });
    const planned = plan({ facts: stuck });
    expect(planned).toMatchObject({ auto: { action: "suggestion", suggestion: "fix or quarantine the failing test, then approve" } });
  });

  it("is not given twice for the same stop: the second answer takes another option", () => {
    const stop = facts({ escalation: "other", reason: "the stage failed the same way", requested: { options: ["run the stage again", "run the stage again with a clean install"] } });
    expect(plan({ facts: stop, sameStop: 1, used: ["run the stage again"] })).toMatchObject({ auto: { suggestion: "run the stage again with a clean install" } });
  });

  it("leaves the gate to a person when every option repeats what was already done", () => {
    const stop = facts({ escalation: "other", reason: "the stage failed the same way", requested: { options: ["run the stage again"] } });
    expect(plan({ facts: stop, sameStop: 1, used: ["Run the stage again"] })).toMatchObject({ autoOff: expect.stringMatching(/repeat/) });
  });

  it("counts the suggestions the machine gave, by stop", () => {
    const answers = machineAnswers([
      { kind: "escalated", decision: "approved", response: { by: "machine", signature: "a", suggestion: "run the stage again" } },
      { kind: "escalated", decision: "approved", response: { by: "machine", signature: "b", suggestion: "merge the base" } },
      { kind: "escalated", decision: "approved", response: { signature: "a", suggestion: "a person's" } },
    ]);
    expect(answers.suggestions.get("a")).toEqual(["run the stage again"]);
  });
});

describe("a wait of the machine's own that ran out, labelled as an environment step", () => {
  it("is still retried at once: the harness rule wins over the steps waiting does not fix (a CI watch that did not settle sat 3.5 h at a gate)", () => {
    const stuck = facts({ escalation: "env_broken", reason: "CI did not settle in 45m", requested: { step: "checks", fault: "harness", options: ["watch CI again: the jobs may have finished since"] } });
    expect(plan({ facts: stuck })).toMatchObject({ auto: { at: OPENED.toISOString(), attempt: 1 } });
    expect(plan({ facts: stuck, sameStop: 1 })).toMatchObject({ autoOff: expect.stringMatching(/came back/) });
  });

  it("leaves a real environment step to a person when the stop is not the machine's own", () => {
    const secret = facts({ escalation: "env_broken", reason: "a secret is missing", requested: { step: "checks", fault: "environment" } });
    expect(plan({ facts: secret })).toMatchObject({ autoOff: expect.stringMatching(/environment needs a change/) });
  });
});

describe("the ship gate's record of automatic answers", () => {
  it("keeps every suggestion of the table whole", () => {
    for (const stop of Object.values(STOPS)) if (stop.suggest) expect(stop.suggest.length).toBeLessThanOrEqual(AUTO_LINE_SUGGESTION_MAX);
    const suggestion = STOPS.flaky_tests.suggest!;
    const record = autoAnswerRecord([{ kind: "escalated", decision: "approved", response: { by: "machine", suggestion }, requested: { reason: "the upload test failed once" }, decidedAt: OPENED }]);
    expect(record?.lines[0]).toContain(suggestion);
  });
});
