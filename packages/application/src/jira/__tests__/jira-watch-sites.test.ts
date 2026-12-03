// JiraWatch over several sites, with the pipeline in memory. One site's behaviour on the real store is in jira-watch.test.ts.
import type { JiraLink, TaskState } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { bareLink, sameLink } from "@hardness/domain/jira";
import type { TaskRow } from "@hardness/domain/tasks";
import { ACME, BETA, siteSet } from "@hardness/testing/jira";
import { JiraAuthError, JiraError, JiraForbiddenError, JiraRateLimitError } from "../jira.ts";
import { JiraWatch } from "../jira-watch.ts";

const link = (site: string, key: string, over: Partial<JiraLink> = {}): JiraLink => ({ ...bareLink(key, `https://${site}/browse/${key}`), ...over });

function wire(jiraOf: Record<string, JiraLink>, over: { enabled?: () => boolean } = {}) {
  let now = new Date("2026-12-01T12:00:00Z");
  const issues = [{ key: "PLAT-1" }, { key: "PLAT-2" }];
  const set = siteSet({ [ACME]: { issues, me: { accountId: "A", displayName: "A", email: null, timeZone: "UTC" } }, [BETA]: { issues, me: { accountId: "B", displayName: "B", email: null, timeZone: "Asia/Tokyo" } } }, () => now);
  let seq = 0;
  const rows = new Map(Object.entries(jiraOf).map(([id, jira]) => [id, { id, state: "draft" as TaskState, source: null, jira, seq: ++seq } as unknown as TaskRow]));
  const writes: string[] = [];
  const events: Array<[string, string]> = [];
  const pipeline = {
    list: async () => [...rows.values()],
    get: async (id: string) => rows.get(id)!,
    record: async (id: string, kind: string) => void events.push([id, kind]),
    setJira: async (id: string, jira: JiraLink | null) => {
      const before = rows.get(id)!;
      if (sameLink(before.jira, jira)) return before;
      writes.push(id);
      rows.set(id, { ...before, jira, seq: ++seq } as unknown as TaskRow);
      return rows.get(id)!;
    },
  };
  const published: string[] = [];
  const warnings: string[] = [];
  const watch = new JiraWatch({ pipeline, sites: set.sites, intervalMs: 300_000, publish: (t) => void published.push(t.id), now: () => now, warn: (m) => void warnings.push(m), ...over });
  return { ...set, watch, rows, writes, events, published, warnings, later: (ms: number) => (now = new Date(now.getTime() + ms)) };
}

describe("JiraWatch over several sites", () => {
  it("reads each ticket's issue on its own site, the same key on two of them, with each site's timezone", async () => {
    const { watch, rows, fakes } = wire({ a: link(ACME, "PLAT-1"), b: link(BETA, "PLAT-1") });
    fakes[ACME]!.issues.get("PLAT-1")!.status = "Doing";
    fakes[BETA]!.issues.get("PLAT-1")!.status = "Review";
    await watch.pollOnce();
    expect(rows.get("a")!.jira).toMatchObject({ status: "Doing", timeZone: "UTC", site: ACME });
    expect(rows.get("b")!.jira).toMatchObject({ status: "Review", timeZone: "Asia/Tokyo", site: BETA });
  });

  it("ends only the failing site's pass, whatever it failed with, and keeps its tickets as last read", async () => {
    for (const error of [new JiraAuthError("no"), new JiraRateLimitError("slow", 60_000), new JiraError("GET issue: fetch failed")]) {
      const { watch, rows, fakes, sites } = wire({ a: link(ACME, "PLAT-1", { status: "Old" }), a2: link(ACME, "PLAT-2", { status: "Old" }), b: link(BETA, "PLAT-1") });
      const asked = vi.fn(() => Promise.reject(error));
      fakes[ACME]!.issue = asked;
      await watch.pollOnce();
      expect(asked).toHaveBeenCalledTimes(1);
      expect(rows.get("a")!.jira!.status).toBe("Old");
      expect(rows.get("b")!.jira!.status).toBe("To Do");
      const [acme, beta] = sites.statuses();
      expect(acme!.problem).not.toBeNull();
      expect(beta!.problem).toBeNull();
      expect(beta!.polledAt).not.toBeNull();
    }
  });

  it("goes on past one issue the token may not read", async () => {
    const { watch, rows, fakes, sites } = wire({ a: link(ACME, "PLAT-1"), a2: link(ACME, "PLAT-2") });
    const issue = fakes[ACME]!.issue;
    fakes[ACME]!.issue = (key) => (key === "PLAT-1" ? Promise.reject(new JiraForbiddenError("hidden")) : issue(key));
    await watch.pollOnce();
    expect(rows.get("a2")!.jira!.status).toBe("To Do");
    expect(sites.statuses()[0]!.problem).toBeNull();
  });

  it("leaves a limited site alone until the time it asked for, while the other is read", async () => {
    const { watch, fakes, later, rows } = wire({ a: link(ACME, "PLAT-1"), b: link(BETA, "PLAT-1") });
    const issue = fakes[ACME]!.issue;
    const limited = vi.fn(() => Promise.reject(new JiraRateLimitError("slow", 120_000)));
    fakes[ACME]!.issue = limited;
    await watch.pollOnce();
    fakes[BETA]!.issues.get("PLAT-1")!.status = "Done";
    await watch.pollOnce();
    expect(limited).toHaveBeenCalledTimes(1);
    expect(rows.get("b")!.jira!.status).toBe("Done");
    fakes[ACME]!.issue = issue;
    later(120_001);
    await watch.pollOnce();
    expect(rows.get("a")!.jira!.status).toBe("To Do");
  });

  it("neither writes nor publishes a ticket whose issue shows nothing new, and publishes one that it wrote", async () => {
    const { watch, writes, published, later } = wire({ a: link(ACME, "PLAT-1"), b: link(BETA, "PLAT-2") });
    await watch.pollOnce();
    expect([...writes].sort()).toEqual(["a", "b"]);
    expect([...published].sort()).toEqual(["a", "b"]);
    later(300_000);
    await watch.pollOnce();
    expect(writes).toHaveLength(2);
    expect(published).toHaveLength(2);
  });

  it("does not write back over a link that was changed while the issue was read", async () => {
    const { watch, rows, fakes } = wire({ a: link(ACME, "PLAT-1") });
    const issue = fakes[ACME]!.issue;
    fakes[ACME]!.issue = async (key) => {
      rows.set("a", { ...rows.get("a")!, jira: link(BETA, "PLAT-2") });
      return issue(key);
    };
    await watch.pollOnce();
    expect(rows.get("a")!.jira).toMatchObject({ key: "PLAT-2", site: BETA });
  });

  it("does nothing while settings/jira is off, and stops a pass when it is turned off or the site's credential changes", async () => {
    let on = false;
    const { watch, rows, fakes, setCredentials, credentials } = wire({ a: link(ACME, "PLAT-1"), a2: link(ACME, "PLAT-2") }, { enabled: () => on });
    await watch.pollOnce();
    expect(rows.get("a")!.jira!.status).toBeNull();
    on = true;
    const issue = fakes[ACME]!.issue;
    fakes[ACME]!.issue = (key) => ((on = false), issue(key));
    await watch.pollOnce();
    expect(rows.get("a2")!.jira!.status).toBeNull();
    on = true;
    fakes[ACME]!.issue = (key) => (setCredentials(credentials().map((c) => ({ ...c, token: "n3w" }))), issue(key));
    await watch.pollOnce();
    expect(rows.get("a2")!.jira!.status).toBeNull();
  });

  it("skips a ticket whose site has no credential", async () => {
    const { watch, rows, fakes } = wire({ a: link("gone.atlassian.net", "PLAT-1"), b: link(BETA, "PLAT-1") });
    const asked = vi.spyOn(fakes[ACME]!, "issue");
    await watch.pollOnce();
    expect(asked).not.toHaveBeenCalled();
    expect(rows.get("a")!.jira!.status).toBeNull();
    expect(rows.get("b")!.jira!.status).toBe("To Do");
  });

  it("warns of each site's refused token and expiry once, with none of Jira's words", async () => {
    const { watch, warnings, fakes, setCredentials, credentials, later } = wire({ a: link(ACME, "PLAT-1"), b: link(BETA, "PLAT-1") });
    setCredentials(credentials().map((c) => (c.site === BETA ? { ...c, tokenExpiresAt: "2026-12-05" } : c)));
    fakes[ACME]!.issue = () => Promise.reject(new JiraAuthError("token rejected: secret summary"));
    await watch.pollOnce();
    later(16 * 60_000);
    await watch.pollOnce();
    expect(warnings.filter((w) => w.includes(ACME))).toHaveLength(1);
    expect(warnings.filter((w) => w.includes(BETA) && w.includes("expires in 4 day(s)"))).toHaveLength(1);
    expect(warnings.join()).not.toContain("secret");
  });

  it("records jira.moved once, on the ticket of the site whose issue ended", async () => {
    const { watch, events, fakes, later } = wire({ a: link(ACME, "PLAT-1"), b: link(BETA, "PLAT-1") });
    Object.assign(fakes[BETA]!.issues.get("PLAT-1")!, { status: "Done", statusCategory: "done" });
    await watch.pollOnce();
    later(300_000);
    await watch.pollOnce();
    expect(events).toEqual([["b", "jira.moved"]]);
  });
});
