import { fsPort } from "@hardness/testing/adapters/fs";
import { gitPort } from "@hardness/testing/adapters/git";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { StageContext } from "@application/shared/ports.ts";
import { verifyRunner } from "../verify.ts";

const BASE = "b".repeat(40);
const FIRST = "1".repeat(40);
const SECOND = "2".repeat(40);
const checks = [
  { name: "api unit", run: "yarn test:api", paths: ["apps/api/**"] },
  { name: "client unit", run: "yarn test:client", paths: ["apps/client/**"] },
  { name: "lint", run: "yarn lint" },
];

/** One card run through Verify twice, with one state folder: what ran each time. */
const twice = async (opts: { changedSince: string[]; base2?: string; baseChanged?: string[] }) => {
  const stateDir = mkdtempSync(join(tmpdir(), "verify-reuse-"));
  const calls: string[] = [];
  let head = FIRST;
  const run = verifyRunner({
    git: gitPort,
    fs: fsPort,
    exec: async (_command, args) => (calls.push(String(args[1])), { code: 0, stdout: "", stderr: "" }),
    runPack: null,
    stateDir,
    gitIdentity: async () => ({ name: "A", email: "a@x.dev" }),
    policy: async () => ({ checks, services: {} }),
    changedPaths: async () => ["apps/api/a.ts", "apps/client/c.ts"],
    headOf: async () => head,
    changedBetween: async (_path, from, to) => (from === FIRST && to === SECOND ? opts.changedSince : opts.base2 && opts.baseChanged && from === BASE && to === opts.base2 ? opts.baseChanged : null),
  });
  const context = (base: string) => ({ task: { id: "t1", worktreePath: "/wt", repoPath: "/repo" }, stage: "verifying", attempt: 1, runId: `run-${head}`, approvals: [], firstInputCommit: base, signal: new AbortController().signal }) as unknown as StageContext;
  await run(context(BASE));
  const first = [...calls];
  calls.length = 0;
  head = SECOND;
  const result = await run(context(opts.base2 ?? BASE));
  return { first, second: [...calls], result };
};

describe("Verify keeps a check that passed when the fix touched none of its paths (DISCOVER-300)", () => {
  it("reruns the client checks after a client fix and keeps the api check", async () => {
    const { first, second, result } = await twice({ changedSince: ["apps/client/src/viewer.ts"] });
    expect(first).toEqual(["yarn test:api", "yarn test:client", "yarn lint"]);
    expect(second).toEqual(["yarn test:client", "yarn lint"]);
    expect(result.detail).toMatchObject({ checks: expect.arrayContaining([expect.objectContaining({ name: "api unit", ok: true, reused: `passed at ${FIRST.slice(0, 8)}, the fix touched none of its paths` })]) });
  });

  it("keeps even the whole-suite check after a docs-only fix", async () => {
    const { second } = await twice({ changedSince: ["docs/api.md"] });
    expect(second).toEqual([]);
  });

  it("reruns every check once the card moved onto a new base whose changes are unknown", async () => {
    const { second } = await twice({ changedSince: ["apps/client/src/viewer.ts"], base2: "d".repeat(40) });
    expect(second).toEqual(["yarn test:api", "yarn test:client", "yarn lint"]);
  });

  it("after a move, keeps a check that neither the fix nor the base's new commits reach, and reruns the rest", async () => {
    const { second, result } = await twice({ changedSince: ["apps/client/src/viewer.ts"], base2: "d".repeat(40), baseChanged: ["apps/admin/src/main.tsx"] });
    expect(second).toEqual(["yarn test:client", "yarn lint"]);
    expect(result.detail).toMatchObject({ checks: expect.arrayContaining([expect.objectContaining({ name: "api unit", reused: `passed at ${FIRST.slice(0, 8)}; neither the fix nor the base's new commits touched its paths` })]) });
  });

  it("after a move, reruns every check when the base changed a lockfile", async () => {
    const { second } = await twice({ changedSince: ["docs/api.md"], base2: "d".repeat(40), baseChanged: ["yarn.lock"] });
    expect(second).toEqual(["yarn test:api", "yarn test:client", "yarn lint"]);
  });

  it("after a move, keeps every check when the fix and the base changed only documentation", async () => {
    const { second } = await twice({ changedSince: ["docs/api.md"], base2: "d".repeat(40), baseChanged: ["README.md"] });
    expect(second).toEqual([]);
  });
});
