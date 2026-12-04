import { describe, expect, it } from "vitest";

import { findJiraAddress, issueId, parseIssueId, siteName, siteOfLink, siteOfSource, siteUrl, withoutIssueAddresses } from "../jira-site.ts";

describe("a Jira site's name", () => {
  it("is its host, lowercase, whatever form the address comes in", () => {
    for (const address of ["acme.atlassian.net", "https://acme.atlassian.net", "https://ACME.atlassian.net/", "https://acme.atlassian.net/browse/PLAT-1", " acme.atlassian.net/ "]) expect(siteName(address)).toBe("acme.atlassian.net");
    expect(siteUrl("acme.atlassian.net")).toBe("https://acme.atlassian.net");
    for (const bad of ["", "http://acme.atlassian.net", "acme", "https://", "https://user:pw@acme.atlassian.net", "acme.atlassian.net evil", null, undefined]) expect(siteName(bad)).toBeNull();
  });

  it("is in an issue's id, so one key on two sites is two ids", () => {
    expect(issueId("acme.atlassian.net", "PLAT-1")).toBe("acme.atlassian.net/PLAT-1");
    expect(parseIssueId("acme.atlassian.net/PLAT-1")).toEqual({ site: "acme.atlassian.net", key: "PLAT-1" });
    expect(parseIssueId("PLAT-1")).toEqual({ site: null, key: "PLAT-1" });
    for (const bad of ["acme/PLAT-1#2", "../PLAT-1", "acme.atlassian.net/plat-1", "o/a#3", ""]) expect(parseIssueId(bad)).toBeNull();
  });
});

describe("the site a link or a source names", () => {
  const link = { key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1" };
  it("is its own field, else the host of its url (a row from before sites), else unknown", () => {
    expect(siteOfLink({ ...link, site: "beta.atlassian.net" })).toBe("beta.atlassian.net");
    expect(siteOfLink(link)).toBe("acme.atlassian.net");
    expect(siteOfLink({ key: "PLAT-1", url: "" })).toBeNull();
    expect(siteOfSource({ kind: "jira", issueType: null, ...link })).toBe("acme.atlassian.net");
    expect(siteOfSource({ kind: "jira", issueType: null, ...link, site: "beta.atlassian.net" })).toBe("beta.atlassian.net");
    expect(siteOfSource({ kind: "github", repo: "o/a", number: 1, url: "https://github.com/o/a/issues/1" })).toBeNull();
  });
});

describe("an issue's address in a text", () => {
  const text = "see https://beta.atlassian.net/browse/OPS-9 and https://acme.atlassian.net/browse/PLAT-7?focused=1.";
  it("names the first issue of a configured site", () => {
    expect(findJiraAddress(text, ["acme.atlassian.net"])).toEqual({ site: "acme.atlassian.net", key: "PLAT-7" });
    expect(findJiraAddress(text, ["acme.atlassian.net", "beta.atlassian.net"])).toEqual({ site: "beta.atlassian.net", key: "OPS-9" });
    expect(findJiraAddress("https://acme.atlassian.net/jira/software/c/projects/PLAT/boards/1?selectedIssue=PLAT-8", ["acme.atlassian.net"])).toEqual({ site: "acme.atlassian.net", key: "PLAT-8" });
    expect(findJiraAddress("PLAT-7", ["acme.atlassian.net"])).toBeNull();
  });

  it("is cut out before a bare key is looked for, so another site's key never links to this one", () => {
    expect(withoutIssueAddresses("a https://other.atlassian.net/browse/PLAT-7 b")).toBe("a  b");
  });
});
