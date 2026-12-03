import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { validateLunaConfig } from "@hardness/domain/projects";
import { proveConfig } from "../config-proof.ts";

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
});
