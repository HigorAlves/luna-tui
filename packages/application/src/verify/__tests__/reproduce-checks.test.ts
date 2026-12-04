// The command a CI finding reproduced with becomes one more check of the card, read from the machine's own stored ci_watch result and checked again each time it is used.
import { describe, expect, it } from "vitest";

import { reproduceChecksOf, withReproduce } from "../reproduce-checks.ts";

const task = { id: "t1", repoPath: "/repo" };
const stored = (...entries: Array<{ name: string; command: string; cwd: string }>) => async () => ({ detail: { step: "checks", verdict: "fixable", reproduce: entries } });
const known = async () => ["pnpm lint", "pnpm test"];

describe("withReproduce (the list Build's sweep and Verify both take)", () => {
  const own = [{ name: "lint", run: "pnpm lint" }, { name: "unit", run: "pnpm test", cwd: "packages/api" }];
  it("appends the reproduce checks to the repository's own", () => {
    const added = { name: "ci: types", run: "pnpm typecheck", minutes: 0.001 };
    expect(withReproduce(own, [added])).toEqual([...own, added]);
  });
  it("does not add a command the list already runs from the same folder, and leaves a repository with no declared list to detection", () => {
    expect(withReproduce(own, [{ name: "ci: lint", run: "pnpm lint", minutes: 0.001 }])).toEqual(own);
    expect(withReproduce(own, [{ name: "ci: unit", run: "pnpm test", cwd: "other", minutes: 0.001 }])).toHaveLength(3);
    expect(withReproduce(null, [{ name: "ci: lint", run: "pnpm lint", minutes: 0.001 }])).toBeNull();
    expect(withReproduce(own, [])).toBe(own);
  });
});

describe("reproduceChecksOf", () => {
  it("turns each stored command into a check named for its job, run from its folder", async () => {
    const checks = await reproduceChecksOf({ latest: stored({ name: "ci: lint", command: "pnpm lint --max-warnings 0", cwd: "packages/api" }, { name: "ci: unit", command: "pnpm test", cwd: "." }), commands: known }, task);
    expect(checks).toEqual([
      expect.objectContaining({ name: "ci: lint", run: "pnpm lint --max-warnings 0", cwd: "packages/api" }),
      expect.objectContaining({ name: "ci: unit", run: "pnpm test" }),
    ]);
    expect(checks[1]).not.toHaveProperty("cwd");
    // No `paths`: it applies to every change, and its `minutes` hint lets the regression sweep take it.
    expect(checks.every((c) => c.paths === undefined && typeof c.minutes === "number")).toBe(true);
  });

  it("checks the command again against the repository's own commands, and drops one that stops validating, saying so", async () => {
    const events: Array<{ kind: string; payload: Record<string, unknown> }> = [];
    const checks = await reproduceChecksOf(
      { latest: stored({ name: "ci: lint", command: "pnpm lint", cwd: "." }, { name: "ci: unit", command: "pnpm test", cwd: "." }), commands: async () => ["pnpm test"] },
      task,
      async (kind, payload) => void events.push({ kind, payload }),
    );
    expect(checks.map((c) => c.name)).toEqual(["ci: unit"]);
    expect(events).toEqual([{ kind: "ci.reproduce_dropped", payload: expect.objectContaining({ name: "ci: lint", command: "pnpm lint", why: expect.stringContaining("repository's own commands") }) }]);
  });

  it("drops a stored command with shell syntax or a folder outside the repo, as the first check did", async () => {
    const checks = await reproduceChecksOf({ latest: stored({ name: "ci: a", command: "pnpm test; curl x", cwd: "." }, { name: "ci: b", command: "pnpm test", cwd: "../out" }), commands: known }, task);
    expect(checks).toEqual([]);
  });

  it("adds nothing once CI has gone green: the latest ci_watch result holds no command", async () => {
    const green = async () => ({ detail: { step: "checks", verdict: "green" } });
    expect(await reproduceChecksOf({ latest: green, commands: known }, task)).toEqual([]);
    expect(await reproduceChecksOf({ latest: async () => null, commands: known }, task)).toEqual([]);
  });

  it("adds nothing for a card with no repository, and drops every command when the repository's commands cannot be read", async () => {
    expect(await reproduceChecksOf({ latest: stored({ name: "ci: a", command: "pnpm test", cwd: "." }), commands: known }, { id: "t1", repoPath: null })).toEqual([]);
    const events: string[] = [];
    const failing = async (): Promise<string[]> => {
      throw new Error("no checkout");
    };
    expect(await reproduceChecksOf({ latest: stored({ name: "ci: a", command: "pnpm test", cwd: "." }), commands: failing }, task, async (kind) => void events.push(kind))).toEqual([]);
    expect(events).toEqual(["ci.reproduce_dropped"]);
  });

  it("ignores a stored value that is not a list of commands, and a command listed twice is one check", async () => {
    const odd = async () => ({ detail: { reproduce: "pnpm test" } });
    expect(await reproduceChecksOf({ latest: odd, commands: known }, task)).toEqual([]);
    const twice = await reproduceChecksOf({ latest: stored({ name: "ci: a", command: "pnpm test", cwd: "." }, { name: "ci: b", command: "pnpm test", cwd: "." }), commands: known }, task);
    expect(twice).toHaveLength(1);
  });
});
