import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { validateLunaConfig } from "@hardness/domain/projects";
import { type ProofRig, proveConfig } from "../config-proof.ts";

describe("a proof's checks", () => {
  beforeEach(() => void vi.stubEnv("GH_TOKEN", "gh-secret-value"));
  afterEach(() => void vi.unstubAllEnvs());

  it("never get the machine's GitHub token, whatever runs them", async () => {
    const seen: NodeJS.ProcessEnv[] = [];
    const file = validateLunaConfig({ checks: [{ name: "unit", run: "pnpm test" }] });
    await proveConfig(file, { exec: async (_c, _a, options) => (seen.push(options.env ?? {}), { code: 0, stdout: "", stderr: "" }), repoPath: "/r", signal: new AbortController().signal, stage: "setup" });
    expect(seen).toHaveLength(1);
    expect(Object.values(seen[0]!)).not.toContain("gh-secret-value");
    expect(seen[0]).toMatchObject({ HARDNESS_STAGE: "setup", PATH: process.env.PATH });
  });

  it("gives every check the clone's own HEAD as LUNA_BASE_SHA: a proof has no card, so its change starts where the clone is", async () => {
    const seen: NodeJS.ProcessEnv[] = [];
    const file = validateLunaConfig({ checks: [{ name: "unit", run: "pnpm test" }, { name: "lint", run: "pnpm lint" }] });
    const rig: ProofRig = { workspace: async () => ({ path: "/clone", head: "d".repeat(40), close: async () => {} }), app: async () => ({ ok: true, seconds: 0, refused: [] }) };
    await proveConfig(file, { exec: async (_c, _a, options) => (seen.push(options.env ?? {}), { code: 0, stdout: "", stderr: "" }), repoPath: "/r", signal: new AbortController().signal, stage: "setup", rig });
    expect(seen.map((env) => env.LUNA_BASE_SHA)).toEqual(["d".repeat(40), "d".repeat(40)]);
  });

  it("sets no LUNA_BASE_SHA when the clone's HEAD is unknown, or there is no clone", async () => {
    const seen: NodeJS.ProcessEnv[] = [];
    const file = validateLunaConfig({ checks: [{ name: "unit", run: "pnpm test" }] });
    const exec = async (_c: string, _a: string[], options: { env?: NodeJS.ProcessEnv }) => (seen.push(options.env ?? {}), { code: 0, stdout: "", stderr: "" });
    const rig: ProofRig = { workspace: async () => ({ path: "/clone", close: async () => {} }), app: async () => ({ ok: true, seconds: 0, refused: [] }) };
    await proveConfig(file, { exec, repoPath: "/r", signal: new AbortController().signal, stage: "setup", rig });
    await proveConfig(file, { exec, repoPath: "/r", signal: new AbortController().signal, stage: "setup" });
    expect(seen).toHaveLength(2);
    for (const env of seen) expect(env).not.toHaveProperty("LUNA_BASE_SHA");
  });
});
