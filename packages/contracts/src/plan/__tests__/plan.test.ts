import { describe, expect, it } from "vitest";

import { PlanAnswer, TestDesignAnswer } from "../../packs/packs.ts";
import { Plan, PlanStep, isPlainRepoPath, Scenario, criteriaOf, planOf, reviseCriteria, scenarioOf, scenarioText, scenariosOfAnswer, AnswerScenario, stepOf, stepsOfAnswer } from "../plan.ts";
import { PlanContext, Slice, TestCase } from "../../stage/stage.ts";

describe("the v2.2 plan contracts", () => {
  it("reads a case written before v2.2 as a scenario: an id from its place, the criterion by its id, the approach kept", () => {
    const criteria = criteriaOf(["A coupon applied twice counts once", "The cart shows the discounted total"]);
    expect(criteria).toEqual([
      { id: "C1", text: "A coupon applied twice counts once" },
      { id: "C2", text: "The cart shows the discounted total" },
    ]);
    const scenario = scenarioOf({ title: "second click is a no-op", criterion: "A coupon applied twice counts once", approach: "pnpm test cart" }, 0, criteria);
    expect(scenario).toMatchObject({ id: "S1", criterion_ref: "C1", type: "happy", title: "second click is a no-op", approach: "pnpm test cart" });
    expect(Scenario.safeParse(scenario).success).toBe(true);
    // A case stored before this wave is still a valid scenario on the wire.
    expect(Scenario.safeParse({ title: "t", criterion: null, approach: "a" }).success).toBe(true);
  });

  it("gives a case with no matching criterion a null ref, and a case with no criterion a null ref", () => {
    const criteria = criteriaOf(["a", "b"]);
    expect(scenarioOf({ title: "t", criterion: "zzz", approach: "x" }, 2, criteria)).toMatchObject({ id: "S3", criterion_ref: null, given: null, when: null, then: null, layer: null });
    expect(scenarioOf({ title: "t", criterion: null, approach: "x" }, 0, criteria).criterion_ref).toBeNull();
  });

  it("keeps ids stable for the same list, and lets a criteria list with ids pass through", () => {
    const list = ["x", "y", "z"];
    expect(criteriaOf(list)).toEqual(criteriaOf(list));
    expect(criteriaOf([{ id: "C9", text: "kept" }])).toEqual([{ id: "C9", text: "kept" }]);
  });

  it("passes a v2 scenario through and round-trips it", () => {
    const v2 = Scenario.parse({ id: "S4", criterion_ref: "C2", type: "edge", given: "g", when: "w", then: "t", data_needs: ["fixture"], layer: "e2e", version: 2, title: "x", criterion: "c", approach: "a" });
    expect(scenarioOf(v2, 0, [])).toBe(v2);
    expect(Scenario.parse(JSON.parse(JSON.stringify(v2)))).toEqual(v2);
  });

  it("exports TestCase as the same schema, and a v1 case list parses", () => {
    expect(TestCase).toBe(Scenario);
    const v1 = [{ title: "a", criterion: "c1", approach: "pnpm test" }, { title: "b", criterion: null, approach: "read" }];
    expect(v1.map((c) => TestCase.safeParse(c).success)).toEqual([true, true]);
  });

  it("reads a slice as a plan step: an id, files from touchpoints, done_when from acceptance", () => {
    const slice = Slice.parse({ title: "Add the route", est_loc: 80, touchpoints: ["src/a.ts", "src/b.ts"], acceptance: ["returns 200"] });
    const step = stepOf(slice, 1);
    expect(step).toMatchObject({ id: "P2", description: "Add the route", files: ["src/a.ts", "src/b.ts"], done_when: ["returns 200"] });
    expect(PlanStep.safeParse(step).success).toBe(true);
    expect(PlanStep.safeParse(slice).success).toBe(true);
    expect(stepOf(step, 5)).toEqual(step);
  });

  it("builds a Plan from a v1 plan gate payload", () => {
    const payload = PlanAnswer.parse({
      kind: "done",
      summary: "s",
      brief: "Cap coupons",
      criteria: ["One use per cart"],
      assumptions: ["carts are per user"],
      slices: [{ title: "Cap", est_loc: 40, touchpoints: ["src/cart.ts"], acceptance: ["second use rejected"] }],
      rollback: "revert the commit",
    });
    const plan = planOf({ brief: payload.brief, criteria: payload.criteria, assumptions: payload.assumptions, slices: payload.slices, rollback: payload.rollback });
    expect(plan).toEqual({
      goal: "Cap coupons",
      steps: [{ title: "Cap", est_loc: 40, touchpoints: ["src/cart.ts"], acceptance: ["second use rejected"], id: "P1", description: "Cap", files: ["src/cart.ts"], done_when: ["second use rejected"] }],
      acceptance_criteria: [{ id: "C1", text: "One use per cart" }],
      out_of_scope: [],
      assumptions: ["carts are per user"],
      rollback: "revert the commit",
      version: 2,
      next_criterion: 1,
    });
    expect(Plan.parse(JSON.parse(JSON.stringify(plan)))).toEqual(plan);
  });

  it("carries migration and flags when given, and PlanAnswer accepts them", () => {
    const plan = planOf({ brief: "g", migration: "add column", flags: ["coupons_v2"], outOfScope: ["refunds"] });
    expect(plan).toMatchObject({ migration: "add column", flags: ["coupons_v2"], out_of_scope: ["refunds"] });
    expect(PlanAnswer.safeParse({ kind: "done", summary: "s", outOfScope: ["x"], migration: "m", flags: ["f"] }).success).toBe(true);
  });

  describe("the planner's v2.2 answer", () => {
    const answer = {
      kind: "done",
      summary: "s",
      brief: "Cap coupons",
      criteria: ["One use per cart"],
      steps: [
        { description: "Cap a coupon at one use", files: ["src/cart.ts", { path: "src/coupon-cap.ts", new: true }, { path: "src/cart.ts", new: false }], done_when: ["a second use is rejected", "One use per cart"], est_loc: 40 },
        { description: "Show the cap in the UI", files: [{ path: "src/ui/cart.tsx" }], done_when: ["the UI says so"], est_loc: 20, title: "UI" },
      ],
      outOfScope: ["refunds"],
      rollback: "revert the commit",
      migration: "none",
      flags: ["coupons_cap"],
    };

    it("accepts steps with a description, files (a path, or a path declared new), done_when and est_loc, beside everything a v1 answer had", () => {
      expect(PlanAnswer.safeParse(answer).success).toBe(true);
      expect(PlanAnswer.safeParse({ ...answer, steps: [{ description: "d", files: [], done_when: [], est_loc: -1.5 }] }).success).toBe(false);
      // A v1 answer, slices only, still parses.
      expect(PlanAnswer.safeParse({ kind: "done", summary: "s", slices: [{ title: "t", est_loc: 5, touchpoints: ["a.ts"], acceptance: ["ok"] }] }).success).toBe(true);
    });

    it("reads each step as a plan step and as the slice Build and the scope check read: files are the touchpoints, a new file is declared once", () => {
      const { steps, slices } = stepsOfAnswer(PlanAnswer.parse(answer).steps!);
      expect(steps[0]).toEqual({ title: "Cap a coupon at one use", description: "Cap a coupon at one use", est_loc: 40, files: ["src/cart.ts", "src/coupon-cap.ts"], new_files: ["src/coupon-cap.ts"], done_when: ["a second use is rejected", "One use per cart"], touchpoints: ["src/cart.ts", "src/coupon-cap.ts"], acceptance: ["a second use is rejected", "One use per cart"] });
      expect(steps[1]).toMatchObject({ title: "UI", description: "Show the cap in the UI", files: ["src/ui/cart.tsx"], new_files: [] });
      expect(slices[0]).toEqual({ title: "Cap a coupon at one use", est_loc: 40, touchpoints: ["src/cart.ts", "src/coupon-cap.ts"], acceptance: ["a second use is rejected", "One use per cart"] });
      expect(Slice.safeParse(slices[1]).success).toBe(true);
      expect(PlanStep.safeParse(steps[0]).success).toBe(true);
    });

    it("carries needs as numbers of earlier steps only, deduplicated; drops a step's own number, a later one and a missing one, and keeps their numbers for the plan check", () => {
      const step = (needs?: number[]) => ({ description: "d", files: ["a.ts"], done_when: ["x"], est_loc: 1, ...(needs ? { needs } : {}) });
      const { steps, slices } = stepsOfAnswer([step([]), step([1, 1]), step([3, 2, 9, 1, 2]), step()]);
      expect(steps.map((s) => s.needs)).toEqual([[], [1], [2, 1], undefined]);
      expect(steps[0]).not.toHaveProperty("dropped_needs");
      expect(steps[2]!.dropped_needs).toEqual([3, 9]);
      expect(steps[1]).not.toHaveProperty("dropped_needs");
      expect(slices.map((s) => s.needs)).toEqual([[], [1], [2, 1], undefined]);
      expect(slices[3]).not.toHaveProperty("needs");
      expect(Slice.safeParse(slices[2]).success).toBe(true);
      expect(PlanStep.safeParse(steps[2]).success).toBe(true);
      // A step needing only itself or a later step needs nothing that exists.
      expect(stepsOfAnswer([step([1]), step([5])]).steps.map((s) => s.needs)).toEqual([[], []]);
    });

    it("builds the Plan with ids by position, the version it is given, and migration and flags", () => {
      const parsed = PlanAnswer.parse(answer);
      const { steps } = stepsOfAnswer(parsed.steps!);
      const plan = planOf({ brief: parsed.brief, criteria: parsed.criteria, slices: steps, rollback: parsed.rollback, outOfScope: parsed.outOfScope, migration: parsed.migration, flags: parsed.flags, version: 3 });
      expect(plan).toMatchObject({ goal: "Cap coupons", version: 3, out_of_scope: ["refunds"], migration: "none", flags: ["coupons_cap"], acceptance_criteria: [{ id: "C1", text: "One use per cart" }] });
      expect(plan.steps.map((s) => s.id)).toEqual(["P1", "P2"]);
      expect(plan.steps[0]!.new_files).toEqual(["src/coupon-cap.ts"]);
      expect(planOf({ brief: "g" }).version).toBe(2);
    });

    it("collapses whitespace and caps each model-written field of a step: a newline reaches no later prompt as written", () => {
      const long = "x".repeat(900);
      const { steps, slices } = stepsOfAnswer([{ description: `Cap\n\n  a coupon ${long}`, files: ["a.ts"], done_when: [`line one\nline two ${long}`, "ok"], est_loc: 5 }]);
      expect(steps[0]!.description).not.toMatch(/\s{2}|\n/);
      expect(steps[0]!.description!.length).toBeLessThanOrEqual(500);
      expect(steps[0]!.done_when![0]).toMatch(/^line one line two x+$/);
      expect(steps[0]!.done_when![0]!.length).toBeLessThanOrEqual(500);
      expect(steps[0]!.title).toBe(steps[0]!.description);
      expect(slices[0]!.acceptance).toEqual(steps[0]!.done_when);
    });

    it("collapses whitespace and caps each model-written field of a scenario at 300", () => {
      const long = "y".repeat(500);
      const [s] = scenariosOfAnswer([{ criterion_ref: "C1", type: "happy", given: `a\ncart ${long}`, when: `it is\n\napplied ${long}`, then: `it counts\nonce ${long}`, data_needs: [`a\nfixture ${long}`], layer: "unit" }], criteriaOf(["c"]), 1);
      for (const field of [s!.given!, s!.when!, s!.then!, s!.data_needs![0]!]) {
        expect(field.length).toBeLessThanOrEqual(300);
        expect(field).not.toMatch(/\n|\s{2}/);
      }
      expect(s!.title).not.toMatch(/\n/);
      expect(s!.approach).not.toMatch(/\n/);
    });

    it("takes only plain repo-relative paths from a model: no glob, no absolute path, no `..`, no NUL; the rest is dropped and kept by name", () => {
      for (const ok of ["src/a.ts", "a.ts", "docs/read me.md", ".github/x.yml", "src/a..b.ts", "app/[team]/page.tsx", "app/(shop)/cart.tsx", "app/[...slug]/page.tsx", "a!b.ts"]) expect(isPlainRepoPath(ok), ok).toBe(true);
      for (const bad of ["**", "src/*.ts", "src/**/a.ts", "a?.ts", "{a,b}.ts", "/etc/passwd", "C:\\x", "\\\\host\\share", "../x", "a/../b", "a\0b", "", " ", "x".repeat(301), "a\nb"]) expect(isPlainRepoPath(bad), JSON.stringify(bad)).toBe(false);
      const { steps, slices } = stepsOfAnswer([{ description: "d", files: ["src/a.ts", "**", { path: "../../etc/passwd", new: true }, { path: "src/new.ts", new: true }], done_when: ["x"], est_loc: 1 }]);
      expect(steps[0]).toMatchObject({ files: ["src/a.ts", "src/new.ts"], new_files: ["src/new.ts"], touchpoints: ["src/a.ts", "src/new.ts"], dropped_files: ["**", "../../etc/passwd"] });
      expect(slices[0]!.touchpoints).toEqual(["src/a.ts", "src/new.ts"]);
      expect(stepsOfAnswer([{ description: "d", files: ["a.ts"], done_when: [], est_loc: 1 }]).steps[0]).not.toHaveProperty("dropped_files");
    });

    it("never reuses a retired criterion id: the next id comes from a high-water mark, not from the criteria left", () => {
      const before = criteriaOf(["a", "b", "c"]);
      const dropped = reviseCriteria(before, ["a", "b"], 3);
      expect(dropped).toEqual([{ id: "C1", text: "a" }, { id: "C2", text: "b" }]);
      // C3 was retired; the mark (3) is what is kept on the Plan, so the next new criterion is C4.
      expect(reviseCriteria(dropped, ["a", "b", "d"], 3)).toEqual([{ id: "C1", text: "a" }, { id: "C2", text: "b" }, { id: "C4", text: "d" }]);
      expect(reviseCriteria(dropped, ["a", "d", "e"], 3).map((c) => c.id)).toEqual(["C1", "C4", "C5"]);
      // Without a mark it is still never below the highest id in hand.
      expect(reviseCriteria(before, ["x"]).map((c) => c.id)).toEqual(["C4"]);
    });

    it("starts the Plan's high-water mark at the criteria it has, and reads a Plan written without one", () => {
      expect(planOf({ criteria: ["a", "b"] }).next_criterion).toBe(2);
      const old = { ...planOf({ criteria: ["a"] }) } as Record<string, unknown>;
      delete old.next_criterion;
      expect(Plan.safeParse(old).success).toBe(true);
    });

    it("keeps a criterion's id when a person edits the list: the same text keeps it, a new text takes the next free one", () => {
      const before = criteriaOf(["a", "b", "c"]);
      expect(reviseCriteria(before, ["c", "new", "a"])).toEqual([{ id: "C3", text: "c" }, { id: "C4", text: "new" }, { id: "C1", text: "a" }]);
      expect(reviseCriteria([], ["x"])).toEqual([{ id: "C1", text: "x" }]);
    });
  });

  describe("the designer's v2.2 answer", () => {
    const criteria = criteriaOf(["A coupon applies once", "An expired coupon is refused"]);
    const answer = {
      kind: "done",
      summary: "s",
      scenarios: [
        { criterion_ref: "C1", type: "happy", given: "a cart with one coupon", when: "the coupon is applied twice", then: "the discount counts once", data_needs: ["a coupon fixture"], layer: "unit" },
        { criterion_ref: "C2", type: "failure", given: "an expired coupon", when: "it is applied", then: "the cart shows the expiry error", layer: "integration" },
        { criterion_ref: "C9", type: "edge", given: "x", when: "y", then: "the discount counts once", layer: "e2e" },
      ],
    };

    it("accepts scenarios with a criterion ref, a type, given/when/then and a layer, and still accepts v1 cases", () => {
      expect(TestDesignAnswer.safeParse(answer).success).toBe(true);
      expect(TestDesignAnswer.safeParse({ kind: "done", summary: "s", cases: [{ title: "t", criterion: "c", approach: "run it" }] }).success).toBe(true);
      expect(TestDesignAnswer.safeParse({ ...answer, scenarios: [{ ...answer.scenarios[0], type: "sunny" }] }).success).toBe(false);
      expect(TestDesignAnswer.safeParse({ ...answer, scenarios: [{ ...answer.scenarios[0], layer: "manual" }] }).success).toBe(false);
    });

    it("turns them into scenarios the later stages key on: S ids, the criterion's text, a title from `then`, the round as version", () => {
      const scenarios = scenariosOfAnswer(TestDesignAnswer.parse(answer).scenarios!, criteria, 2);
      expect(scenarios[0]).toEqual({
        id: "S1", title: "the discount counts once", criterion: "A coupon applies once", criterion_ref: "C1", type: "happy",
        given: "a cart with one coupon", when: "the coupon is applied twice", then: "the discount counts once",
        approach: "Given a cart with one coupon, when the coupon is applied twice, then the discount counts once (unit)", data_needs: ["a coupon fixture"], layer: "unit", version: 2,
      });
      expect(scenarios[1]).toMatchObject({ id: "S2", criterion: "An expired coupon is refused", type: "failure", data_needs: [] });
      // An unknown criterion ref ties to nothing; a title another scenario already has is told apart by its id.
      expect(scenarios[2]).toMatchObject({ id: "S3", criterion: null, criterion_ref: null, title: "the discount counts once (S3)" });
      expect(scenarios.every((s) => Scenario.safeParse(s).success)).toBe(true);
    });

    it("says a scenario as given/when/then, or by its approach when it has none (a v1 case)", () => {
      expect(scenarioText({ approach: "a", given: "g", when: "w", then: "th" })).toBe("given g, when w, then th");
      expect(scenarioText({ approach: "run the unit test" })).toBe("run the unit test");
      expect(scenarioText({ approach: "a", given: "g", when: null, then: null })).toBe("a");
    });
  });
});

describe("scenariosOfAnswer across a re-plan", () => {
  const s = (when: string, then: string) => ({ criterion_ref: "C1", type: "happy" as const, given: "a page", when, then, data_needs: [], layer: "unit" as const });
  const criteria = [{ id: "C1", text: "c1" }];
  const first = scenariosOfAnswer([s("a", "one"), s("b", "two"), s("c", "three")], criteria, 1);

  it("numbers S1.. by position with no earlier plan", () => {
    expect(first.map((x) => x.id)).toEqual(["S1", "S2", "S3"]);
  });
  it("keeps the id of an unchanged scenario and gives an inserted one the next number (the site card's re-plan shifted every id after S20)", () => {
    const again = scenariosOfAnswer([s("a", "one"), s("new", "inserted"), s("b", "two"), s("c ", "Three")], criteria, 2, first);
    expect(again.map((x) => x.id)).toEqual(["S1", "S4", "S2", "S3"]);
  });
  it("never gives two scenarios one id, and numbers new ones past the earlier plan's", () => {
    const twice = scenariosOfAnswer([s("a", "one"), s("a", "one"), s("z", "new")], criteria, 2, first);
    expect(twice.map((x) => x.id)).toEqual(["S1", "S4", "S5"]);
  });
});

it("lets a scenario cite a spec frame by id", () => {
  const base = { criterion_ref: "C1", type: "happy", given: "g", when: "w", then: "t", layer: "e2e" } as const;
  expect(AnswerScenario.parse({ ...base, frame_ref: "12:34" }).frame_ref).toBe("12:34");
  expect(AnswerScenario.safeParse({ ...base, frame_ref: "Checkout" }).success).toBe(false);
  expect(Scenario.parse({ title: "t", criterion: null, approach: "a", frame_ref: "12:34" }).frame_ref).toBe("12:34");
});

it("carries a cited frame from the designer's scenario to the stored one, and only then", () => {
  const base = { criterion_ref: "C1", type: "happy", given: "g", when: "w", then: "t", layer: "e2e" } as const;
  const [cited, plain] = scenariosOfAnswer([{ ...base, frame_ref: "12:34" }, { ...base, when: "w2" }], [{ id: "C1", text: "c" }], 1);
  expect(cited!.frame_ref).toBe("12:34");
  expect(plain).not.toHaveProperty("frame_ref");
});

it("hands the planner the design spec and the test designer the frame list", () => {
  const ctx = PlanContext.parse({ record: null, brief: "b", criteria: [], assumptions: [], slices: [], frames: [{ id: "1:2", name: "Checkout", viewport: "1440x900", states: ["default"] }] });
  expect(ctx.frames).toHaveLength(1);
  expect(ctx.designSpec).toBeUndefined();
});
