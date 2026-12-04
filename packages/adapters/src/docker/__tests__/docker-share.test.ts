// A check that is told to take a share of the repository's sandbox size gets that share of its CPUs and memory, and nothing else about it changes.
import { describe, expect, it } from "vitest";

import { sandboxExecutor } from "../docker.ts";
import { type RunDeps } from "@hardness/application/shared";

const NO_DAEMON = { checkSeccomp: async () => {}, checkRuntime: async () => {} } as Partial<RunDeps>;

describe("sandboxExecutor with a share of the size", () => {
  const seen: Array<{ limits?: { cpu: number; memoryGb: number; cacheTrust?: string } ; cacheVolume?: string }> = [];
  const fake = (async (r: (typeof seen)[number]) => (seen.push(r), { code: 0, stdout: "", stderr: "" })) as never;
  const make = () => sandboxExecutor({ machine: "m", imageOf: async () => "img", limitsOf: async () => ({ cpu: 8, memoryGb: 12, cacheTrust: "trusted" as const }) }, fake, NO_DAEMON);

  it("gives the check that share of the CPUs and the memory, at least one CPU and one GB, and leaves the cache volume alone", async () => {
    seen.length = 0;
    const exec = make();
    await exec("true", [], { cwd: "/wt/app/card", repoPath: "/a/shop" });
    await exec("true", [], { cwd: "/wt/app/card", repoPath: "/a/shop", share: { cpu: 0.25, memory: 0.5 } });
    await exec("true", [], { cwd: "/wt/app/card", repoPath: "/a/shop", share: { cpu: 0.01, memory: 0.01 } });
    expect(seen.map((r) => [r.limits?.cpu, r.limits?.memoryGb])).toEqual([[8, 12], [2, 6], [1, 1]]);
    expect(new Set(seen.map((r) => r.cacheVolume)).size).toBe(1);
  });
});
