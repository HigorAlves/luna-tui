// A link read again from Jira with nothing new is the same link, whenever it was read.
import type { JiraLink } from "@hardness/contracts";
import { expect, it } from "vitest";

import { bareLink, sameLink } from "../jira-link.ts";

const link: JiraLink = { ...bareLink("PLAT-1", "https://x/browse/PLAT-1"), status: "Done", syncedAt: "2026-01-01T00:00:00Z", blocked: { wanted: "Done", current: "Open", why: "w", at: "t" } };

it("ignores only when it was read, key order and absent-for-null", () => {
  expect(sameLink(link, { ...link, syncedAt: "2026-02-02T00:00:00Z" })).toBe(true);
  const { timeZone: _t, ...older } = link;
  expect(sameLink(older as JiraLink, link)).toBe(true);
  expect(sameLink({ ...link, blocked: { at: "t", why: "w", current: "Open", wanted: "Done" } }, link)).toBe(true);
  expect(sameLink(null, null)).toBe(true);
});
it.each([{ status: "Open" }, { dueAt: "2026-03-01" }, { blocked: null }, { timeZone: "UTC" }, { blocked: { wanted: "Done", current: "Open", why: "other", at: "t" } }])("sees %j", (change) => {
  expect(sameLink(link, { ...link, ...change })).toBe(false);
  expect(sameLink(link, null)).toBe(false);
});
