import type { Scenario } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { approvedBaseline, carryScenarios, foldRound, lostCriteria } from "../scenario-merge.ts";

const scenario = (id: string, ref: string, text: string): Scenario => ({ id, title: text, criterion: null, criterion_ref: ref, type: "happy", given: "g", when: `when ${text}`, then: `then ${text}`, approach: text, layer: "unit" }) as never;
const gate = (criteria: string[], cases: Scenario[], over: object = {}) => ({ id: "a", taskId: "t", kind: "awaiting_approval", decision: "approved", reason: null, response: null, createdAt: new Date(0), decidedAt: new Date(0), requested: { criteria, cases, ...over } }) as never;
const c = (...texts: string[]) => texts.map((text, i) => ({ id: `C${i + 1}`, text }));
const ids = (list: readonly Scenario[]) => list.map((s) => s.id);

describe("carryScenarios", () => {
  it("follows a criterion by its text when its number moved, and names the scenarios whose criterion is gone", () => {
    const { kept, lost } = carryScenarios([scenario("S1", "C1", "a"), scenario("S2", "C2", "b")], c("alpha", "beta"), c("new", "Alpha  "));
    expect(kept).toEqual([expect.objectContaining({ id: "S1", criterion_ref: "C2" })]);
    expect(ids(lost)).toEqual(["S2"]);
  });
});

describe("approvedBaseline", () => {
  const early = gate(["alpha", "beta"], [scenario("S1", "C1", "a"), scenario("S2", "C2", "b")]);
  const late = gate(["beta", "alpha", "gamma"], [scenario("S3", "C3", "g")]);

  it("takes each criterion from the newest approved plan that had a scenario for it, so a short later plan erases nothing", () => {
    expect(approvedBaseline([early, late], c("beta", "alpha", "gamma")).map((s) => [s.id, s.criterion_ref])).toEqual([["S3", "C3"], ["S1", "C2"], ["S2", "C1"]]);
  });

  it("lets a newer approved scenario take the place of an older one for the same criterion", () => {
    expect(ids(approvedBaseline([early, gate(["alpha", "beta"], [scenario("S9", "C1", "a2")])], c("alpha", "beta")))).toEqual(["S9", "S2"]);
  });

  it("ignores a plan that was sent back, and a criterion the new plan reworded", () => {
    expect(approvedBaseline([{ ...(early as object), decision: "sent_back" } as never], c("alpha"))).toEqual([]);
    expect(approvedBaseline([early], c("alpha, but not beta"))).toEqual([]);
  });
});

describe("foldRound", () => {
  const prior = [scenario("S1", "C1", "a"), scenario("S2", "C2", "b")];

  it("adds what a round answers and keeps what it does not repeat", () => {
    expect(ids(foldRound(prior, { answered: [scenario("S3", "C3", "c")] }).cases)).toEqual(["S1", "S2", "S3"]);
    expect(ids(foldRound(prior, { answered: [] }).cases)).toEqual(["S1", "S2"]);
  });

  it("adds nothing for one it already has, and gives a free number to one whose id is taken", () => {
    expect(ids(foldRound(prior, { answered: [scenario("S7", "C1", "a"), scenario("S2", "C3", "other")] }).cases)).toEqual(["S1", "S2", "S8"]);
  });

  it("replaces by id, and drops by id only with a reason", () => {
    const out = foldRound(prior, { answered: [scenario("S3", "C1", "a2")], replaces: ["S1"], drops: [{ id: "S2", reason: "the review retires it" }, { id: "S9", reason: "unknown" }] });
    expect(ids(out.cases)).toEqual(["S3"]);
    expect(out.dropped).toEqual([{ id: "S2", reason: "the review retires it" }]);
    expect(ids(foldRound(prior, { answered: [], drops: [{ id: "S2", reason: " " }] }).cases)).toEqual(["S1", "S2"]);
  });
});

describe("foldRound, a replacement that says the same", () => {
  it("leaves the original with its id", () => {
    expect(ids(foldRound([scenario("S1", "C1", "a")], { answered: [scenario("S5", "C1", "a")], replaces: ["S1"] }).cases)).toEqual(["S1"]);
  });
});

describe("lostCriteria", () => {
  it("names the gaps an approved plan had a scenario for", () => {
    expect(lostCriteria([gate(["alpha"], [scenario("S1", "C1", "a")])], c("beta", "alpha"), ["C1", "C2"])).toEqual(["C2"]);
  });
});
