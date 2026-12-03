import { describe, expect, it } from "vitest";

import { fakeJira } from "@hardness/testing/jira";
import { JiraAuthError, JiraError, JiraForbiddenError, JiraNotFoundError, JiraRateLimitError, NoJiraTokenError, SiteRequiredError, UnknownSiteError } from "../jira.ts";
import { type JiraCredential, JiraSites, REFUSED_BACKOFF_MS } from "../jira-sites.ts";

const credential = (site: string, over: Partial<JiraCredential> = {}): JiraCredential => ({ id: `c-${site.split(".")[0]}`, site, email: "me@acme.com", token: "t0k3n", cloudId: null, tokenExpiresAt: null, ...over });
const ACME = "acme.atlassian.net";
const BETA = "beta.atlassian.net";

function wire(list: JiraCredential[] = [credential(ACME), credential(BETA)], fakes: Record<string, ReturnType<typeof fakeJira>> = {}) {
  let held = list;
  let now = new Date("2026-12-01T12:00:00Z");
  const connected: string[] = [];
  const changed: string[] = [];
  const noted: Array<[string, unknown]> = [];
  const sites = new JiraSites({
    credentials: { list: () => held },
    connect: (c) => {
      connected.push(`${c.site}:${c.token}`);
      return fakes[c.site] ?? fakeJira({ site: `https://${c.site}` });
    },
    now: () => now,
    onChanged: (site) => changed.push(site),
    noted: (id, what) => noted.push([id, what]),
  });
  return { sites, connected, changed, noted, set: (next: JiraCredential[]) => (held = next), at: (iso: string) => (now = new Date(iso)), later: (ms: number) => (now = new Date(now.getTime() + ms)) };
}

describe("JiraSites", () => {
  it("has one site per credential, named by its address, and one client each", () => {
    const { sites, connected } = wire([credential("https://ACME.atlassian.net/", { id: "c-acme" }), credential(BETA)]);
    expect(sites.list().map((s) => [s.site, s.url, s.credentialId])).toEqual([
      [ACME, `https://${ACME}`, "c-acme"],
      [BETA, `https://${BETA}`, "c-beta"],
    ]);
    sites.list();
    expect(connected).toHaveLength(2);
  });

  it("implies a site only when exactly one is configured", () => {
    expect(() => wire([]).sites.resolve()).toThrow(NoJiraTokenError);
    expect(wire([credential(ACME)]).sites.resolve().site).toBe(ACME);
    expect(wire([credential(ACME)]).sites.resolve("https://acme.atlassian.net").site).toBe(ACME);
    const { sites } = wire();
    expect(() => sites.resolve()).toThrow(SiteRequiredError);
    expect(sites.resolve(BETA).site).toBe(BETA);
    expect(() => sites.resolve("gone.atlassian.net")).toThrow(UnknownSiteError);
    // A named site that is not configured is never swapped for the only one.
    expect(() => wire([credential(ACME)]).sites.resolve(BETA)).toThrow(UnknownSiteError);
  });

  it("finds a link's site by its own name, and gives an unknown one to the only site, never to one of several", () => {
    const { sites, set } = wire();
    expect(sites.forLink({ url: `https://${BETA}/browse/A-1` })?.site).toBe(BETA);
    expect(sites.forLink({ url: "https://gone.atlassian.net/browse/A-1" })).toBeNull();
    expect(sites.forLink({ url: "" })).toBeNull();
    set([credential(ACME)]);
    expect(sites.forLink({ url: "" })?.site).toBe(ACME);
  });

  it("swaps a client when its secret changes, forgets a deleted one, and leaves the others alone", async () => {
    const { sites, set, connected } = wire();
    const before = sites.resolve(ACME);
    set([credential(ACME, { token: "n3w" }), credential(BETA)]);
    const after = sites.resolve(ACME);
    expect(after).not.toBe(before);
    expect(sites.current(before)).toBe(false);
    expect(sites.current(sites.resolve(BETA))).toBe(true);
    expect(connected).toEqual([`${ACME}:t0k3n`, `${BETA}:t0k3n`, `${ACME}:n3w`]);
    set([credential(BETA)]);
    expect(() => sites.resolve(ACME)).toThrow(UnknownSiteError);
  });

  it("uses the first of two credentials on one site and says so of the other", () => {
    const { sites } = wire([credential(ACME), credential(ACME, { id: "c-2" })]);
    expect(sites.list().map((s) => s.credentialId)).toEqual(["c-acme"]);
    expect(sites.statuses().map((s) => [s.credential, s.problem?.code ?? null])).toEqual([["c-acme", null], ["c-2", "identity_taken"]]);
  });

  it("keeps each site's error, identity and expiry apart", async () => {
    const expired = fakeJira({ site: `https://${ACME}`, failing: { issue: new JiraAuthError("Jira rejected the token: secret words", "2026-11-30T00:00:00Z") } });
    const { sites, changed, noted } = wire(undefined, { [ACME]: expired });
    await expect(sites.resolve(ACME).jira.issue("A-1")).rejects.toBeInstanceOf(JiraAuthError);
    await sites.resolve(BETA).identity();
    const [acme, beta] = sites.statuses();
    expect(acme).toMatchObject({ site: ACME, tokenExpiresAt: "2026-11-30T00:00:00Z", problem: { code: "expired" }, identity: null });
    expect(JSON.stringify(acme)).not.toContain("secret words");
    expect(beta).toMatchObject({ site: BETA, tokenExpiresAt: null, problem: null, error: null, identity: { accountId: "A-ME", displayName: "Higor", timeZone: "America/Sao_Paulo" } });
    expect(changed).toEqual([ACME, BETA]);
    expect(noted.map(([id]) => id)).toEqual(["c-acme", "c-beta"]);
    expect(JSON.stringify([noted, sites.statuses()])).not.toContain("t0k3n");
  });

  it("holds only the site that was rate limited, for the time it asked, its own calls included", async () => {
    const limited = fakeJira({ site: `https://${ACME}`, issues: [{ key: "A-1" }], failing: { issue: new JiraRateLimitError("slow down", 60_000) } });
    const { sites, later } = wire(undefined, { [ACME]: limited });
    const acme = sites.resolve(ACME);
    await expect(acme.jira.issue("A-1")).rejects.toBeInstanceOf(JiraRateLimitError);
    expect(acme.ready()).toBe(false);
    expect(sites.resolve(BETA).ready()).toBe(true);
    // Nothing is asked of it before the time is up.
    let calls = 0;
    limited.me = async () => (calls++, { accountId: "A", displayName: "H", email: null, timeZone: null });
    await expect(acme.jira.me()).rejects.toBeInstanceOf(JiraRateLimitError);
    expect(calls).toBe(0);
    later(60_001);
    expect(acme.ready()).toBe(true);
    await acme.jira.me();
    expect(calls).toBe(1);
    expect(sites.statuses()[0]).toMatchObject({ problem: null, error: null, backoffUntil: null });
  });

  it("keeps a rate limit that came while another call of the site was answered", async () => {
    const jira = fakeJira({ site: `https://${ACME}`, issues: [{ key: "A-1" }], failing: { issue: new JiraRateLimitError("slow", 60_000) } });
    let answer: () => void = () => {};
    const me = jira.me;
    jira.me = () => new Promise((resolve) => (answer = () => resolve(me())));
    const { sites } = wire([credential(ACME)], { [ACME]: jira });
    const acme = sites.resolve();
    const slow = acme.jira.me();
    await expect(acme.jira.issue("A-1")).rejects.toBeInstanceOf(JiraRateLimitError);
    answer();
    await slow;
    expect(acme.ready()).toBe(false);
    expect(acme.status().problem?.code).toBe("rate_limited");
  });

  it("lets a loop rest after a refused token while a person's call still goes out", async () => {
    const refused = fakeJira({ site: `https://${ACME}`, failing: { me: new JiraAuthError("no") } });
    const { sites, later } = wire([credential(ACME)], { [ACME]: refused });
    const acme = sites.resolve();
    await expect(acme.jira.me()).rejects.toBeInstanceOf(JiraAuthError);
    expect(acme.ready()).toBe(false);
    await expect(acme.jira.me()).rejects.toBeInstanceOf(JiraAuthError);
    later(REFUSED_BACKOFF_MS + 1);
    expect(acme.ready()).toBe(true);
  });

  it("tells a site that cannot be reached from an issue that cannot be read", async () => {
    const acme = fakeJira({ site: `https://${ACME}`, failing: { issue: new JiraError("GET issue: fetch failed") } });
    const beta = fakeJira({ site: `https://${BETA}`, failing: { issue: new JiraForbiddenError("no permission"), me: new JiraForbiddenError("no scope") } });
    const { sites } = wire(undefined, { [ACME]: acme, [BETA]: beta });
    await sites.resolve(ACME).jira.issue("A-1").catch(() => {});
    expect(sites.statuses()[0]!.problem).toMatchObject({ code: "unreachable" });
    await sites.resolve(BETA).jira.issue("A-1").catch(() => {});
    expect(sites.statuses()[1]!.problem).toBeNull();
    await sites.resolve(BETA).jira.me().catch(() => {});
    expect(sites.statuses()[1]!.problem).toMatchObject({ code: "missing_scope" });
    // An answer, even a 404, means the site is there again.
    acme.issue = async (key) => Promise.reject(new JiraNotFoundError(key));
    await sites.resolve(ACME).jira.issue("A-1").catch(() => {});
    expect(sites.statuses()[0]!.problem).toBeNull();
  });

  it("asks who it is once per credential", async () => {
    const jira = fakeJira({ site: `https://${ACME}` });
    let asked = 0;
    const me = jira.me;
    jira.me = () => (asked++, me());
    const { sites } = wire([credential(ACME)], { [ACME]: jira });
    await Promise.all([sites.resolve().identity(), sites.resolve().identity()]);
    await sites.resolve().identity();
    expect(asked).toBe(1);
  });
});
