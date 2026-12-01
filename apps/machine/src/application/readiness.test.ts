import { describe, expect, it } from "vitest";
import { readinessNotes, readinessProblems } from "./readiness.ts";

const ready = { gitToken: "t", github: "env" as const, githubUndecided: false, identity: { name: "n", email: "e@x" }, stubReason: null };

describe("what keeps the machine from doing its job", () => {
  it("is nothing when it has a token, an identity and real stages", () => {
    expect(readinessProblems(ready)).toEqual([]);
  });

  it("says apart what git pushes with and what the API is called with", () => {
    expect(readinessProblems({ ...ready, github: null })).toEqual([expect.stringMatching(/no GitHub credential.*API/)]);
    expect(readinessProblems({ ...ready, gitToken: null, github: "store" })).toEqual([expect.stringMatching(/GH_TOKEN is empty.*git/)]);
    expect(readinessProblems({ ...ready, gitToken: null, github: null })).toHaveLength(2);
  });

  it("git and the API being two accounts is a note and no problem, and is said only when they hold different tokens", () => {
    expect(readinessProblems({ ...ready, github: "store" })).toEqual([]);
    expect(readinessNotes({ gitToken: "a", apiToken: "b" })).toEqual([expect.stringMatching(/git pushes with GH_TOKEN/)]);
    expect(readinessNotes({ gitToken: "a", apiToken: "a" })).toEqual([]);
    expect(readinessNotes({ gitToken: null, apiToken: "b" })).toEqual([]);
    expect(readinessNotes({ gitToken: "a", apiToken: null })).toEqual([]);
    expect(readinessNotes({ gitToken: "a", apiToken: "b" }).join()).not.toMatch(/\b[ab]\b\s*(and|,)\s*\b[ab]\b/);
  });

  it("says that GitHub waits to be decided, and how", () => {
    expect(readinessProblems({ ...ready, githubUndecided: true })).toEqual([expect.stringMatching(/github.*undecided.*PATCH \/settings\/github/)]);
  });

  it("names a missing GitHub token and how to start the machine with one", () => {
    const [problem, ...rest] = readinessProblems({ ...ready, gitToken: null });
    expect(rest).toEqual([]);
    expect(problem).toMatch(/GitHub token/);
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
    expect(readinessProblems({ gitToken: null, github: "env", githubUndecided: false, identity: null, stubReason: "no Claude credential" })).toHaveLength(3);
  });
});
