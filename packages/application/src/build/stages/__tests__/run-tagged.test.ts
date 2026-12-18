import type { CheckSpec } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { runTaggedChecks } from "../run-tagged.ts";

const check = (name: string, run: string, extra: Partial<CheckSpec> = {}): CheckSpec => ({ name, run, ...extra }) as CheckSpec;

function rig(checks: CheckSpec[] | null, reply = { code: 1, stdout: "FAILED tests/test_cart.py::test_export - NameError", stderr: "" }) {
  const ran: string[][] = [];
  const deps = {
    exec: async (command: string, args: string[]) => (ran.push([command, ...args]), reply),
    policy: async () => ({ checks, services: {} }),
  };
  const input = { worktree: "/w", repoPath: "/r", env: {}, files: ["tests/test_cart.py"] };
  return { deps, ran, input };
}

describe("runTaggedChecks puts the worktree back", () => {
  // A tiny worktree: git's dirty lines, which the run's command changes while it runs.
  function tree(before: string[], during: string[]) {
    let lines = before;
    const calls = { restored: [] as string[][], removed: [] as string[][] };
    const r = rig([check("unit tests", "pytest -q")]);
    r.deps.exec = async () => ((lines = during), { code: 1, stdout: "FAILED tests/test_cart.py::test_export - NameError", stderr: "" });
    return {
      ...r,
      calls,
      deps: { ...r.deps, tree: { dirtyFiles: async () => lines, head: async () => "abc123", restoreFiles: async (_w: string, ref: string, files: string[]) => void calls.restored.push([ref, ...files]), removeFiles: async (_w: string, files: string[]) => void calls.removed.push(files) } },
    };
  }

  it("removes the files the run made, restores the tracked file it changed, and keeps the writer's untracked test", async () => {
    const t = tree(["?? tests/test_x.py"], ["?? tests/test_x.py", "?? coverage.xml", "?? .coverage", " M src/acme/cart.py"]);
    await runTaggedChecks(t.deps, t.input);
    expect(t.calls.removed).toEqual([["coverage.xml", ".coverage"]]);
    expect(t.calls.restored).toEqual([["abc123", "src/acme/cart.py"]]);
  });

  it("leaves a file that was already dirty before the run", async () => {
    const t = tree([" M tests/test_cart.py"], [" M tests/test_cart.py"]);
    await runTaggedChecks(t.deps, t.input);
    expect(t.calls).toEqual({ restored: [], removed: [] });
  });
});

describe("runTaggedChecks", () => {
  it("narrows a pytest check to the tagged file, skips lint, and returns the run's text", async () => {
    const r = rig([check("lint", "ruff check ."), check("unit tests", "pytest -q")]);
    const out = await runTaggedChecks(r.deps, r.input);
    expect(r.ran).toEqual([["sh", "-c", "pytest -q tests/test_cart.py"]]);
    expect(out?.text).toContain("NameError");
  });

  it("strips the check's folder from the files, and skips a check whose folder holds none of them", async () => {
    const r = rig([check("api tests", "pytest", { cwd: "api" }), check("web tests", "vitest run", { cwd: "web" })]);
    await runTaggedChecks(r.deps, { ...r.input, files: ["api/tests/test_cart.py"] });
    expect(r.ran).toEqual([["sh", "-c", "cd 'api' && pytest tests/test_cart.py"]]);
  });

  it("runs a check's own narrow line with the quoted files, in the check's folder", async () => {
    const r = rig([check("api tests", "pytest -q", { cwd: "api", narrow: "python3 -m pytest tests/test_1_setup_db.py {files} -q" })]);
    await runTaggedChecks(r.deps, { ...r.input, files: ["api/tests/test_cart.py", "api/tests/test_order.py"] });
    expect(r.ran).toEqual([["sh", "-c", "cd 'api' && python3 -m pytest tests/test_1_setup_db.py 'tests/test_cart.py' 'tests/test_order.py' -q"]]);
  });

  it("does not run a narrow check for a file that is not a plain relative path", async () => {
    const r = rig([check("tests", "pnpm test", { narrow: "pytest {files}" })]);
    expect(await runTaggedChecks(r.deps, { ...r.input, files: ["tests/a b.py"] })).toBeNull();
    expect(await runTaggedChecks(r.deps, { ...r.input, files: ["tests/$(x).py"] })).toBeNull();
    expect(r.ran).toEqual([]);
  });

  it("is null when no check can be narrowed to the files, or the run cannot start", async () => {
    const none = rig([check("make test", "make test"), check("lint", "ruff check .")]);
    expect(await runTaggedChecks(none.deps, none.input)).toBeNull();
    expect(none.ran).toEqual([]);
    expect(await runTaggedChecks(rig(null).deps, none.input)).toBeNull();
    const broken = rig([check("tests", "pytest")]);
    broken.deps.exec = async () => {
      throw new Error("no sandbox");
    };
    expect(await runTaggedChecks(broken.deps, broken.input)).toBeNull();
  });
});
