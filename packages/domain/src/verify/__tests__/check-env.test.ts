import { describe, expect, it } from "vitest";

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
