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
