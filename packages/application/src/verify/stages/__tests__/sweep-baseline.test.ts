import { describe, expect, it } from "vitest";

import { alsoOnBase, confirmOnBase, failingLinesOf, rebaseWhenBaseRed } from "../sweep-baseline.ts";
import { tailOf } from "../sweep.ts";

// DISC-53: develop's own lint has 24 errors in files the card never touched; its unit tests fail in the sandbox on lambdas it does not touch.
const baseLint = ["packages/domain/src/Task/index.ts:8:1 assist/source/organizeImports FIXABLE", "  × The imports and exports are not sorted.", "apps/admin/src/a.ts:3:1 format", "  × Formatter would have printed the following content:", "Checked 900 files in 2.1s. Found 24 errors."].join("\n");

describe("alsoOnBase: a failing check counts as already failing only when the base fails the same way", () => {
  it("is true when every failing line on the card is also in the base's output, timings aside", () => {
    const card = ["packages/domain/src/Task/index.ts:8:1 assist/source/organizeImports FIXABLE", "  × The imports and exports are not sorted.", "Checked 912 files in 2.4s. Found 24 errors."].join("\n");
    expect(alsoOnBase(card, baseLint)).toBe(true);
  });

  it("is false when the card fails on a line the base does not (a lint error in the card's own file hides behind no red base)", () => {
    const card = [baseLint, "apps/lambdas/evaluation/src/app.ts:1:1 format", "  × Formatter would have printed the following content:"].join("\n");
    expect(alsoOnBase(card, baseLint)).toBe(false);
  });

  it("pairs Biome's own layout: the file on a header line, a blank line, then the failing line (DISC-53's card-added test file passed as the base's)", () => {
    const header = (path: string, rule: string) => `${path} ${rule} ━━━━━━━━━━━━━━━━━━━━`;
    const base = [header("packages/domain/src/Task/index.ts:8:1", "assist/source/organizeImports  FIXABLE "), "", "  × The imports and exports are not sorted.", "", header("apps/admin/src/a.ts", "format"), "", "  × Formatter would have printed the following content:", "    46 46 │   const op = OPERATIONS[0]"].join("\n");
    const card = [base, "", header("apps/lambdas/evaluation/src/legacyContract.integration.test.ts", "format"), "", "  × Formatter would have printed the following content:", "    48    │ - const fixture = 1"].join("\n");
    expect(alsoOnBase(card, base)).toBe(false);
    expect(alsoOnBase(base, base)).toBe(true);
  });

  it("is false when the base passes, or the card names no failing line it could compare", () => {
    expect(alsoOnBase(" FAIL  src/a.test.ts > x", "")).toBe(false);
    expect(alsoOnBase("ERROR run failed", baseLint)).toBe(false);
  });

  it("takes a timing test that fails on both with different measured values as the base's, and keeps exact numbers apart (DISCOVER-301)", () => {
    const run = (ms: string) => ` FAIL  src/audit/redact.test.ts > redaction cost > scrubs a 200 KB string in under 50 ms\nAssertionError: expected ${ms} to be less than 50`;
    expect(alsoOnBase(run("66.93116599999996"), run("58.402130000000014"))).toBe(true);
    expect(alsoOnBase(" FAIL  src/a.test.ts > save\nAssertionError: expected 404 to be 200", " FAIL  src/a.test.ts > save\nAssertionError: expected 500 to be 200")).toBe(false);
  });

  it("takes the same failures as the base's when the card added passing tests, and keeps a new failure the card's (DISCOVER-309)", () => {
    const run = (failed: number, files: string, tests: string) =>
      ` FAIL  src/adapters/sftp/sshKeyUtils.test.ts > round-trips through ssh-keygen\n Test Files  1 failed | ${files}\n      Tests  ${failed} failed | ${tests}`;
    expect(alsoOnBase(run(2, "19 passed (20)", "670 passed (672)"), run(2, "17 passed (18)", "667 passed (669)"))).toBe(true);
    expect(alsoOnBase("Tests: 2 failed, 670 passed, 672 total", "Tests: 2 failed, 667 passed, 669 total")).toBe(true);
    expect(alsoOnBase(run(3, "19 passed (20)", "669 passed (672)"), run(2, "17 passed (18)", "667 passed (669)"))).toBe(false);
  });

  it("reads the failing lines of a test runner, durations and counts aside", () => {
    expect(failingLinesOf(" FAIL  src/a.test.ts > x 12ms\nok\n × b 3ms")).toEqual(["FAIL src/a.test.ts > x", "× b"]);
  });
});

describe("confirmOnBase: the sweep's failing checks asked again on the base", () => {
  const checks = [{ name: "lint", run: "yarn lint" }, { name: "admin unit tests", run: "yarn turbo run test:unit" }];
  const lintTail = baseLint;
  const testTail = " FAIL  src/forms/forms.service.test.ts > save\nAssertionError: expected 404 to be 200";
  const outcome = { status: "failed" as const, ran: ["lint", "admin unit tests"], failed: [{ name: "lint", tail: lintTail }, { name: "admin unit tests", tail: testTail }] };

  it("takes a check that fails on the base the same way out of the failures, notes it, and removes the clone; one that passes there still blocks", async () => {
    const removed: string[] = [];
    const ranIn: string[] = [];
    const result = await confirmOnBase(outcome, {
      checks,
      base: async () => "a".repeat(40),
      clone: async () => ({ path: "/clones/base" }),
      remove: async (p) => void removed.push(p),
      run: async (commands, cwd) => (ranIn.push(cwd), { reports: commands.map((c) => (c.name === "lint" ? { name: c.name, ok: false, tail: baseLint } : { name: c.name, ok: true, tail: "" })) }),
    });
    expect(result.failed.map((f) => f.name)).toEqual(["admin unit tests"]);
    expect(result.status).toBe("failed");
    expect(result.redOnBase).toEqual(["lint"]);
    expect(result.note).toMatch(/already failing on the base \(aaaaaaaa\).*lint/);
    expect(ranIn).toEqual(["/clones/base"]);
    expect(removed).toEqual(["/clones/base"]);
  });

  it("ends a check that is partly the base's with the failing lines that are the change's alone, so Build fixes only its own (DISC-53: the full lint list mixed develop's 22 errors with the card's)", async () => {
    const cardLint = [baseLint, "apps/lambdas/evaluation/src/app.test.ts:1:1 assist/source/organizeImports", "  × The imports and exports are not sorted."].join("\n");
    const result = await confirmOnBase({ ...outcome, failed: [{ name: "lint", tail: cardLint }] }, { checks, base: async () => "c".repeat(40), clone: async () => ({ path: "/c" }), remove: async () => {}, run: async () => ({ reports: [{ name: "lint", ok: false, tail: baseLint }] }) });
    expect(result.failed).toHaveLength(1);
    const own = result.failed[0]!.own!.join("\n");
    expect(own).toContain("apps/lambdas/evaluation/src/app.test.ts:1:1");
    expect(own).not.toContain("packages/domain/src/Task/index.ts");
    expect(result.failed[0]!.base).toBe("cccccccc");
    expect(result.failed[0]!.tail).not.toContain("not yours to fix");
  });

  it("passes the sweep when every failure is the base's", async () => {
    const result = await confirmOnBase({ ...outcome, failed: [{ name: "lint", tail: lintTail }] }, { checks, base: async () => "b".repeat(40), clone: async () => ({ path: "/c" }), remove: async () => {}, run: async () => ({ reports: [{ name: "lint", ok: false, tail: baseLint }] }) });
    expect(result).toMatchObject({ status: "passed", failed: [], redOnBase: ["lint"] });
  });

  it("leaves the outcome as it was when the base cannot be asked", async () => {
    const deps = { checks, clone: async () => ({ path: "/c" }), remove: async () => {}, run: async () => ({ reports: [] }) };
    expect(await confirmOnBase(outcome, { ...deps, base: async () => null })).toEqual(outcome);
    expect(await confirmOnBase(outcome, { ...deps, base: async () => "c".repeat(40), clone: async () => Promise.reject(new Error("no clone")) })).toEqual(outcome);
    expect(await confirmOnBase({ status: "passed", ran: ["lint"], failed: [] }, { ...deps, base: async () => "c".repeat(40) })).toEqual({ status: "passed", ran: ["lint"], failed: [] });
  });
});

// Build kept the shortened tail of the base's output in the store that Verify reads as the whole output: two lint errors of the base's own, in the
// middle of its last lines, were missing from it, and Verify blamed them on a card that never touched their files.
describe("confirmOnBase: the base's whole output is what is kept and compared, not its shortened tail", () => {
  const errors = Array.from({ length: 30 }, (_, i) => [`src/f${i}.ts:1:1 assist/source/organizeImports  FIXABLE  ━━━━━━━━━━`, "", "  × The imports and exports are not sorted.", "", "  > 1 │ import a", "    2 │ import b", ""].join("\n"));
  const whole = [...errors, "check ━━━━━━━━━━", "", "  × Some errors were emitted while running checks."].join("\n");
  const cardsOwn = "src/card.ts:1:1 lint/unused  ━━━━━━━━━━\n\n  × This variable is unused.\n";
  const checks = [{ name: "lint", run: "yarn lint" }];
  const ask = async (cardOutput: string, colour = (text: string) => text) => {
    const kept = new Map<string, { output?: string }>();
    const result = await confirmOnBase(
      { status: "failed", ran: ["lint"], failed: [{ name: "lint", tail: tailOf(cardOutput) }], outputs: { lint: cardOutput } },
      {
        checks,
        base: async () => "a".repeat(40),
        clone: async () => ({ path: "/clones/base" }),
        remove: async () => {},
        run: async () => ({ reports: [{ name: "lint", ok: false, tail: tailOf(whole) }], ended: { lint: { code: 1, timedOut: false, text: colour(whole) } } }),
        answers: { cache: { get: (k) => kept.get(k) as never, set: (k, a) => void kept.set(k, a) } },
      },
    );
    return { result, kept: [...kept.values()][0]?.output ?? "" };
  };

  it("keeps every failing line, so a reader of the store finds the base's own errors wherever they are", async () => {
    const { result, kept } = await ask(whole);
    expect(result.redOnBase).toEqual(["lint"]);
    expect(alsoOnBase(whole, kept)).toBe(true);
  });

  it("tells one error of the card's from the base's, wherever it is in the output", async () => {
    const shifted = [...errors.slice(0, 27), cardsOwn, ...errors.slice(27), "check ━━━━━━━━━━", "", "  × Some errors were emitted while running checks."].join("\n");
    const { result } = await ask(shifted);
    expect(result.redOnBase).toBeUndefined();
    expect(result.failed[0]!.own!.join("\n")).toContain("src/card.ts:1:1");
    expect(result.failed[0]!.own!.join("\n")).not.toContain("src/f28.ts");
    expect(result.failed[0]!.base).toHaveLength(8);
    expect(result.failed[0]!.tail).not.toContain("not yours to fix");
  });

  it("compares a coloured output with an uncoloured one, and leaves the whole outputs out of what Build is handed", async () => {
    const { result } = await ask(whole, (text) => text.replaceAll("×", "\u001b[31m×\u001b[39m"));
    expect(result.redOnBase).toEqual(["lint"]);
    expect(result).not.toHaveProperty("outputs");
  });
});

describe("rebaseWhenBaseRed: a card whose base is red too moves to the latest default branch once (DISCOVER-300)", () => {
  const [oldBase, tip, head, moved, tests] = ["a", "b", "c", "d", "e"].map((c) => c.repeat(40)) as [string, string, string, string, string];
  const deps = (over: Partial<Parameters<typeof rebaseWhenBaseRed>[1]> = {}) => {
    const calls: string[] = [];
    let at = head;
    const d: Parameters<typeof rebaseWhenBaseRed>[1] = {
      card: "card-1",
      tried: new Set<string>(),
      probe: async () => ({ tip, conflicts: false }),
      holds: async () => false,
      dirty: async () => false,
      head: async () => at,
      rebase: async () => (calls.push("rebase"), (at = moved), { ok: true }),
      firstAfter: async (base) => (base === tip ? tests : null),
      ...over,
    };
    return { d, calls };
  };

  it("rebases when a check is red on the base too and the default branch moved past it, and names the new base and tests commit", async () => {
    const { d, calls } = deps();
    expect(await rebaseWhenBaseRed({ baseRed: ["integration"], hasTestsCommit: true }, d)).toEqual({ from: head, to: moved, base: tip, testsCommit: tests });
    expect(calls).toEqual(["rebase"]);
  });

  it("keeps today's behaviour when no failing check is red on the base, or the default branch did not move past it", async () => {
    expect(await rebaseWhenBaseRed({ baseRed: [], hasTestsCommit: true }, deps().d)).toBeNull();
    const held = deps({ holds: async () => true });
    expect(await rebaseWhenBaseRed({ baseRed: ["integration"], hasTestsCommit: true }, held.d)).toBeNull();
    expect(held.calls).toEqual([]);
  });

  it("changes nothing on a conflict, a dirty tree or a rebase that stops", async () => {
    for (const over of [{ probe: async () => ({ tip, conflicts: true }) }, { dirty: async () => true }, { rebase: async () => ({ ok: false }) }]) {
      const { d } = deps(over);
      expect(await rebaseWhenBaseRed({ baseRed: ["integration"], hasTestsCommit: true }, d)).toBeNull();
    }
  });

  it("tries once per card and default-branch commit: no loop", async () => {
    const { d, calls } = deps();
    await rebaseWhenBaseRed({ baseRed: ["integration"], hasTestsCommit: false }, d);
    expect(await rebaseWhenBaseRed({ baseRed: ["integration"], hasTestsCommit: false }, d)).toBeNull();
    expect(calls).toEqual(["rebase"]);
    void oldBase;
  });
});

describe("confirmOnBase names the checks red on the base, excused or not", () => {
  it("lists a check the base fails in other lines as baseRed, while it still blocks the card", async () => {
    const outcome = { status: "failed" as const, ran: ["integration"], failed: [{ name: "integration", tail: " FAIL  src/new.integration.test.ts > card's own" }] };
    const result = await confirmOnBase(outcome, {
      checks: [{ name: "integration", run: "yarn test:integration" }],
      base: async () => "a".repeat(40),
      clone: async () => ({ path: "/clones/base" }),
      remove: async () => {},
      run: async (commands) => ({ reports: commands.map((c) => ({ name: c.name, ok: false, tail: " FAIL  src/old.integration.test.ts > the base's" })) }),
    });
    expect(result.failed.map((f) => f.name)).toEqual(["integration"]);
    expect(result.baseRed).toEqual(["integration"]);
  });
});
