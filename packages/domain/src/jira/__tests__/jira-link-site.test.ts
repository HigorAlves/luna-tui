import type { JiraLink, TaskSource } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { bareLink, detectLink, jiraOf, sameLink } from "../jira-link.ts";

const ACME = "acme.atlassian.net";
const BETA = "beta.atlassian.net";

describe("detectLink", () => {
  it("links a bare key only when exactly one site is configured", () => {
    expect(detectLink(["PLAT-7 login", ""], [ACME])).toMatchObject({ key: "PLAT-7", site: ACME, url: `https://${ACME}/browse/PLAT-7` });
    expect(detectLink(["PLAT-7 login", ""], [ACME, BETA])).toBeNull();
    expect(detectLink(["PLAT-7 login", ""], [])).toBeNull();
  });

  it("links a full address to its own site, whatever is configured beside it, the title before the text", () => {
    expect(detectLink(["login", `see https://${BETA}/browse/OPS-2`], [ACME, BETA])).toMatchObject({ key: "OPS-2", site: BETA });
    expect(detectLink(["PLAT-7", `see https://${ACME}/browse/PLAT-9`], [ACME])).toMatchObject({ key: "PLAT-9" });
  });

  it("never links the key inside another site's address to the one that is configured", () => {
    expect(detectLink(["see https://gone.atlassian.net/browse/OPS-2", ""], [ACME])).toBeNull();
    expect(detectLink(["see https://gone.atlassian.net/browse/OPS-2 like PLAT-1", ""], [ACME])).toMatchObject({ key: "PLAT-1", site: ACME });
  });
});

describe("a link", () => {
  const link: JiraLink = { ...bareLink("PLAT-1", `https://${ACME}/browse/PLAT-1`), status: "To Do", syncedAt: "2026-12-01T00:00:00Z" };
  it("names its site from its url", () => {
    expect(link.site).toBe(ACME);
    expect(bareLink("PLAT-1", "").site).toBeNull();
    const source = { kind: "jira", key: "PLAT-1", url: `https://${BETA}/browse/PLAT-1`, issueType: null } as TaskSource;
    expect(jiraOf({ jira: null, source })).toMatchObject({ site: BETA });
  });

  it("is the same when nothing but the sync time, or a site the url already says, changed", () => {
    expect(sameLink(link, { ...link, syncedAt: "2026-12-02T00:00:00Z" })).toBe(true);
    const { site: _site, ...before } = link;
    expect(sameLink(before, link)).toBe(true);
    expect(sameLink({ ...link, timeZone: undefined, linkedAt: undefined }, { ...link, timeZone: null, linkedAt: null })).toBe(true);
    for (const change of [{ status: "Done" }, { priority: "High" }, { dueAt: "2026-12-24" }, { blocked: { wanted: "Done", current: null, why: "x", at: "t" } }, { linkedAt: "t" }, { timeZone: "UTC" }, { site: BETA }, { key: "PLAT-2" }]) expect(sameLink(link, { ...link, ...change })).toBe(false);
    expect(sameLink(null, link)).toBe(false);
    expect(sameLink(link, null)).toBe(false);
    expect(sameLink(null, null)).toBe(true);
    // A link that carries a blocked mark: dropping it or changing one field of it is a change.
    const blocked = { ...link, blocked: { wanted: "Done", current: "Open", why: "w", at: "t" } };
    for (const change of [{ blocked: null }, { blocked: { wanted: "Done", current: "Open", why: "other", at: "t" } }, { status: "Open" }, { dueAt: "2026-03-01" }, { timeZone: "UTC" }]) expect(sameLink(blocked, { ...blocked, ...change }), JSON.stringify(change)).toBe(false);
    // jsonb hands the blocked mark back in its own key order.
    expect(sameLink({ ...link, blocked: { wanted: "A", current: null, why: "x", at: "t" } }, { ...link, blocked: { at: "t", why: "x", current: null, wanted: "A" } })).toBe(true);
  });
});
