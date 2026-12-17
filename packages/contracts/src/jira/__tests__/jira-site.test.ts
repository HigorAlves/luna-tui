import { describe, expect, it } from "vitest";

import { JiraSiteAddress, JiraSiteText, jiraSiteOf } from "../jira-site.ts";

describe("jiraSiteOf", () => {
  it("lowercases the address and drops the https scheme and one trailing slash", () => {
    expect(jiraSiteOf("https://ACME.Atlassian.net/")).toBe("acme.atlassian.net");
    expect(jiraSiteOf("Acme.atlassian.net")).toBe("acme.atlassian.net");
  });

  it("keeps a port and drops nothing else", () => {
    expect(jiraSiteOf("https://jira.acme.test:8443")).toBe("jira.acme.test:8443");
  });
});

describe("JiraSiteAddress", () => {
  it("parses every accepted form to the same site name", () => {
    for (const address of ["acme.atlassian.net", "https://acme.atlassian.net", "https://ACME.atlassian.net/"]) expect(JiraSiteAddress.parse(address)).toBe("acme.atlassian.net");
  });

  it("gives the same answer as jiraSiteOf", () => {
    expect(JiraSiteAddress.parse("https://Jira.Acme.test:8443/")).toBe(jiraSiteOf("https://Jira.Acme.test:8443/"));
  });

  it("refuses a plain http address, a path, a name with no dot, a user part and a space", () => {
    for (const bad of ["http://acme.atlassian.net", "acme.atlassian.net/browse/X-1", "acme", "https://user@acme.atlassian.net", "acme.atlassian.net x", "", "https://"]) expect(JiraSiteAddress.safeParse(bad).success, bad).toBe(false);
  });

  it("accepts an address of 255 characters and refuses one of 256", () => {
    const host = (length: number) => `${"a".repeat(length - 4)}.com`;
    expect(JiraSiteAddress.safeParse(host(255)).success).toBe(true);
    expect(JiraSiteAddress.safeParse(host(256)).success).toBe(false);
  });
});

describe("JiraSiteText", () => {
  it("takes the same addresses but leaves the text as it was written", () => {
    expect(JiraSiteText.parse("https://ACME.atlassian.net/")).toBe("https://ACME.atlassian.net/");
    expect(JiraSiteText.safeParse("http://acme.atlassian.net").success).toBe(false);
  });
});
