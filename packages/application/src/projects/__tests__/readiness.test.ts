import { describe, expect, it } from "vitest";
import { readinessProblems } from "../readiness.ts";

const ready = { github: "env" as const, githubUndecided: false, identity: { name: "n", email: "e@x" }, stubReason: null };

describe("what keeps the machine from doing its job", () => {
  it("is nothing when it has a token, an identity and real stages", () => {
    expect(readinessProblems(ready)).toEqual([]);
  });

  it("is not a missing GH_TOKEN when an account is stored: git is answered with it as the API is", () => {
    for (const github of ["store", "env", "file"] as const) expect(readinessProblems({ ...ready, github })).toEqual([]);
  });

  it("says that GitHub waits to be decided, and how", () => {
    expect(readinessProblems({ ...ready, githubUndecided: true })).toEqual([expect.stringMatching(/github.*undecided.*PATCH \/settings\/github/)]);
  });

  it("names a missing GitHub token and how to start the machine with one", () => {
    const [problem, ...rest] = readinessProblems({ ...ready, github: null });
    expect(rest).toEqual([]);
    expect(problem).toMatch(/no GitHub account/);
    expect(problem).toMatch(/pnpm start/);
  });

  it("names a missing git identity, which every card's commits need", () => {
    const [problem, ...rest] = readinessProblems({ ...ready, identity: null });
    expect(rest).toEqual([]);
    expect(problem).toMatch(/git has no identity/);
    expect(problem).toMatch(/LUNA_GIT_NAME/);
  });

  it("names the reason the stages are stubs, but not when there is none (agents off on purpose)", () => {
    expect(readinessProblems({ ...ready, stubReason: "image hardness-runner:dev is missing (pnpm runner:build)" })).toEqual(["every stage is a stub: image hardness-runner:dev is missing (pnpm runner:build)"]);
    expect(readinessProblems({ ...ready, stubReason: null })).toEqual([]);
  });

  it("lists every problem at once", () => {
    expect(readinessProblems({ github: null, githubUndecided: false, identity: null, stubReason: "no Claude credential" })).toHaveLength(3);
  });
});
