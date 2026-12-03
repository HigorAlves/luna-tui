import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { proveConfig } from "@hardness/application/projects";
import { validateLunaConfig } from "@domain/projects/luna-config.ts";
import { checkEnv } from "../check-env.ts";

describe("checkEnv: what a repository's own command may inherit", () => {
  it("keeps the ordinary environment and drops every credential of the machine's", () => {
    const env = checkEnv({
      PATH: "/bin", HOME: "/home/x", LANG: "C", CI: "1", HARDNESS_STAGE: "x",
      GH_TOKEN: "gh", GITHUB_TOKEN: "gh2", GH_ENTERPRISE_TOKEN: "e", GITHUB_ENTERPRISE_TOKEN: "e2", MACHINE_API_TOKEN: "api", MACHINE_JIRA_TOKEN: "j", MACHINE_SLACK_USER_TOKEN: "s",
      OPENAI_API_KEY: "o", CLAUDE_CODE_OAUTH_TOKEN: "c", DATABASE_URL: "postgres://u:p@h/d", LUNA_GIT_CREDENTIAL_SOCKET: "/tmp/s", SSH_AUTH_SOCK: "/tmp/agent",
      GIT_CONFIG_COUNT: "2", GIT_CONFIG_KEY_0: "credential.https://github.com.helper", GIT_CONFIG_VALUE_0: "!helper",
    });
    expect(env).toEqual({ PATH: "/bin", HOME: "/home/x", LANG: "C", CI: "1", HARDNESS_STAGE: "x" });
  });

  it("takes what the check itself adds, last", () => {
    expect(checkEnv({ PATH: "/bin", GH_TOKEN: "gh" }, { HARDNESS_STAGE: "verifying", GIT_AUTHOR_NAME: "Ada" })).toEqual({ PATH: "/bin", HARDNESS_STAGE: "verifying", GIT_AUTHOR_NAME: "Ada" });
  });
});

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
