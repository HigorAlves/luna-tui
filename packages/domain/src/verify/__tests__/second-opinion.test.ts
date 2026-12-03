import { describe, expect, it } from "vitest";

import { secondOpinionNote, secondOpinionOf } from "../second-opinion.ts";

const run = (status: string, over: Record<string, unknown> = {}) => ({ role: "second-opinion", engine: "claude:opus", status, ...over });

describe("the second opinion a review had", () => {
  it("is whole when one answered, whatever failed before it, and the report says nothing", () => {
    const opinion = secondOpinionOf([run("failed", { error: "turns" }), run("answered")]);
    expect(opinion).toEqual({ status: "full" });
    expect(secondOpinionNote(opinion)).toBeNull();
  });

  it("is partial when the best answer came from a part of the reading, and the report names what was not read", () => {
    const opinion = secondOpinionOf([run("partial", { notCovered: ["apps/admin", "infra/cdk"] })]);
    expect(opinion).toEqual({ status: "partial", notCovered: ["apps/admin", "infra/cdk"] });
    expect(secondOpinionNote(opinion)!.body).toContain("apps/admin; infra/cdk");
    expect(secondOpinionNote({ status: "partial" })!.body).toMatch(/used its turns/);
  });

  it("is missing when it failed or was never asked for, with the reason; another helper's answer is not one", () => {
    expect(secondOpinionOf([run("failed", { error: "Reached maximum number of turns (25)" })])).toMatchObject({ status: "missing", reason: expect.stringContaining("maximum") });
    expect(secondOpinionOf([{ role: "iac-reviewer", engine: "claude:sonnet", status: "answered" }])).toMatchObject({ status: "missing", reason: "the reviewer did not ask for one" });
    expect(secondOpinionNote(secondOpinionOf([]))!.title).toBe("this review had no second opinion");
  });

  it("is not known when the run had no helper to ask: nothing is said", () => {
    expect(secondOpinionOf(undefined)).toBeNull();
    expect(secondOpinionNote(null)).toBeNull();
  });
});
