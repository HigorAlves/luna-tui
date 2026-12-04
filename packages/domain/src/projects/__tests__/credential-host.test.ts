import { describe, expect, it } from "vitest";

import { UnsupportedHostError, githubHost, jiraSite } from "../credential-host.ts";

describe("the host a credential is bound to", () => {
  it("is github.com for GitHub, however it is cased", () => {
    expect(githubHost(" GitHub.com ")).toBe("github.com");
  });

  it.each(["", " ", "github.com.evil.com", "evil.com", "github.com@evil.com", "https://github.com", "github.com:443", "github.com/..", "github.com#", "api.github.com", "gıthub.com", "github.com\\.evil.com"])("refuses %j for GitHub", (host) => {
    expect(() => githubHost(host)).toThrow(UnsupportedHostError);
  });

  it.each([
    ["acme.atlassian.net", "https://acme.atlassian.net"],
    ["https://ACME.atlassian.net/", "https://acme.atlassian.net"],
    ["https://jira.acme.com", "https://jira.acme.com"],
  ])("reads the Jira site %j", (typed, site) => {
    expect(jiraSite(typed)).toBe(site);
  });

  it.each([
    "", "acme", "http://acme.atlassian.net", "https://", "https://acme.atlassian.net@evil.com", "https://evil.com/acme.atlassian.net", "https://acme.atlassian.net:8443", "https://acme.atlassian.net?x=1", "https://acme.atlassian.net#x",
    "https://127.0.0.1", "127.0.0.1", "https://[::1]", "localhost", "https://jira.localhost", "printer.local", "db.internal", "https://acme.atlassian.net/jira", "//acme.atlassian.net", "acme..net", "acme.atlassian.net\nevil.com", "https://acme\\.evil.com", "0x7f.1",
  ])("refuses %j for Jira", (typed) => {
    expect(() => jiraSite(typed)).toThrow(UnsupportedHostError);
  });
});
