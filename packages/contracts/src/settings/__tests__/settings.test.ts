import { describe, expect, it } from "vitest";

import { CredentialInput, GithubSettings } from "../settings.ts";

const bots = (trustedBots: string[]) => GithubSettings.safeParse({ trustedBots });
const jira = (over: Record<string, unknown>) => CredentialInput.safeParse({ kind: "jira", site: "acme.atlassian.net", email: "dev@example.com", token: "tok_abc", ...over });

describe("a trusted bot's login", () => {
  it("is kept in lower case with the [bot] suffix, which a person may leave out", () => {
    const got = bots(["CodeRabbitAI", "  Renovate  ", "dependabot[bot]"]);
    expect(got.success && got.data.trustedBots).toEqual(["coderabbitai[bot]", "renovate[bot]", "dependabot[bot]"]);
  });

  it("does not add the suffix twice", () => {
    const got = bots(["review-bot[bot]"]);
    expect(got.success && got.data.trustedBots).toEqual(["review-bot[bot]"]);
  });

  it("refuses a login that GitHub does not issue", () => {
    for (const login of ["", "-lead", "a b", "a_b", "x".repeat(40), "bot[bots]", "[bot]"]) expect(bots([login]).success, login).toBe(false);
  });

  it("accepts the longest login, 39 characters before the suffix", () => {
    expect(bots(["x".repeat(39)]).success).toBe(true);
  });

  it("refuses a key it does not know, so a setting cannot carry a secret by mistake", () => {
    expect(GithubSettings.safeParse({ trustedBots: [], token: "x" }).success).toBe(false);
  });
});

describe("a Jira credential's expiry", () => {
  it("accepts an ISO date, a date-time, null and no value", () => {
    for (const expiresAt of ["2027-01-31", "2027-01-31T10:00:00Z", null, undefined]) expect(jira({ expiresAt }).success, String(expiresAt)).toBe(true);
  });

  it("refuses a text that is not a date, and says what it wants", () => {
    const got = jira({ expiresAt: "next spring" });
    expect(got.success).toBe(false);
    expect(got.error?.issues[0]?.message).toBe("must be an ISO date like 2027-01-31");
  });
});

describe("a credential's secret", () => {
  it("is trimmed, and refused when empty or when it holds a space or a control character", () => {
    const got = jira({ token: "  tok_abc \n" });
    expect(got.success && got.data.kind === "jira" && got.data.token).toBe("tok_abc");
    for (const token of ["", "   ", "tok abc", "tok\tabc", "tok\u0000abc", "toké"]) expect(jira({ token }).success, JSON.stringify(token)).toBe(false);
  });

  it("is refused over 4096 characters and accepted at 4096", () => {
    expect(jira({ token: "x".repeat(4096) }).success).toBe(true);
    expect(jira({ token: "x".repeat(4097) }).success).toBe(false);
  });
});
