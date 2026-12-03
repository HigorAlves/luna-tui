// The other holders of a Jira client, over several sites: incidents, a postmortem's action items, questionnaires, and a PR review's tickets and cards.
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { ComplianceDraft } from "@hardness/contracts";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { bareLink } from "@hardness/domain/jira";
import { ACME, BETA, issueOf, siteSet } from "@hardness/testing/jira";
import { sameSource } from "@application/tickets/backlog.ts";
import { IncidentJob, fromJiraIssue } from "../incidents.ts";
import { questionnaireWriters } from "../compliance-writers.ts";
import { JiraError } from "@application/jira/jira.ts";
import { jiraActionsWriter } from "../jira-actions.ts";
import { type LinkableCard, matchByFact } from "@application/review/pr-link.ts";
import { readTickets } from "@application/review/review-tickets.ts";

let dir: string;
beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "jira-holders-"));
});
afterEach(() => rm(dir, { recursive: true, force: true }));

describe("incidents", () => {
  const incident = (site: string, over = {}) => issueOf({ key: "OPS-9", issueType: "Incident", ...over }, `https://${site}`);
  it("names an incident by its site and key", () => {
    expect(fromJiraIssue(incident(BETA), "t").id).toBe(`jira:${BETA}/OPS-9`);
  });

  it("goes on with an incident kept under its key alone, from before sites, when it is on the same site", async () => {
    let found = [incident(ACME)];
    const job = new IncidentJob({ stateDir: dir, jira: { port: { search: async () => ({ issues: found, nextPageToken: null }) }, jql: "x" } });
    await job.tick();
    const [first] = await job.list();
    // As a machine from before sites kept it.
    const { writeFile, readdir } = await import("node:fs/promises");
    const folder = join(dir, "compliance", "incidents");
    for (const name of await readdir(folder)) await rm(join(folder, name));
    await writeFile(join(folder, "old.json"), JSON.stringify({ ...first, id: "jira:OPS-9", signals: first!.signals.map((s) => ({ ...s, id: "jira:OPS-9" })) }));
    await job.tick();
    expect((await job.list()).map((i) => i.id)).toEqual(["jira:OPS-9"]);
    found = [incident(BETA)];
    await job.tick();
    expect((await job.list()).flatMap((i) => i.signals.map((s) => s.id))).toContain(`jira:${BETA}/OPS-9`);
  });

  it("logs no word of Jira's when the search fails", async () => {
    const logs: string[] = [];
    await new IncidentJob({ stateDir: dir, log: (l) => void logs.push(l), jira: { port: { search: () => Promise.reject(new JiraError("secret summary", 400)) }, jql: "x" } }).tick();
    expect(logs).toEqual(["incidents: jira: Jira answered 400"]);
  });
});

describe("the writers of approved pages", () => {
  const draft = { id: "postmortem:1", title: "P", text: "## Action items\n\n- [ ] One\n" } as ComplianceDraft;
  it("files action items on the site the target names", async () => {
    const { sites, fakes } = siteSet({ [ACME]: {}, [BETA]: {} });
    const write = jiraActionsWriter({ jira: (site) => sites.resolve(site).jira, stateDir: dir });
    await write(draft, { kind: "jira_actions", project: "OPS", site: BETA });
    expect(fakes[BETA]!.writes).toHaveLength(1);
    expect(fakes[ACME]!.writes).toEqual([]);
    await expect(write({ ...draft, id: "postmortem:2" }, { kind: "jira_actions", project: "OPS" })).rejects.toThrow(/several Jira sites/);
  });

  it("comments a questionnaire's answers on the site it came from", async () => {
    const { sites, fakes } = siteSet({ [ACME]: { issues: [{ key: "SEC-1" }] }, [BETA]: { issues: [{ key: "SEC-1" }] } });
    const writers = questionnaireWriters({ wiki: {} as never, sender: {} as never, jira: (site) => sites.resolve(site).jira, stateDir: dir });
    await writers.jira_comment!({ ...draft, id: `questionnaire:jira:${BETA}/SEC-1`, text: "answers" }, { kind: "jira_comment", key: "SEC-1", site: BETA });
    expect(fakes[BETA]!.comments["SEC-1"]).toEqual(["answers"]);
    expect(fakes[ACME]!.comments["SEC-1"]).toBeUndefined();
  });
});

describe("a PR review", () => {
  const card = (id: string, site: string): LinkableCard => ({ id, title: id, description: "", criteria: [], state: "implementing", route: "feature", repoPath: "/r", branch: null, source: null, jira: bareLink("PLAT-1", `https://${site}/browse/PLAT-1`), stateSince: null }) as never;
  const pr = { repo: "o/a", number: 1, url: "https://github.com/o/a/pull/1", headRef: "x", title: "PLAT-1", body: null } as never;
  it("matches a named key to a card of the repository's own site, and to any card when the site is not known", async () => {
    const cards = [card("a", ACME), card("b", BETA)];
    const found = async (site: string | null) => (await matchByFact(cards, pr, ["PLAT-1"], "self", async () => [], site)).map((f) => f.card.id);
    expect(await found(BETA)).toEqual(["b"]);
    expect(await found(null)).toEqual(["a", "b"]);
  });

  it("logs no word of Jira's for a ticket it cannot read", async () => {
    const { fakes } = siteSet({ [ACME]: { failing: { issue: new JiraError("secret summary", 500) } } });
    const logs: string[] = [];
    await readTickets(fakes[ACME]!, ["PLAT-1"], (l) => void logs.push(l));
    expect(logs.join()).toContain("PLAT-1");
    expect(logs.join()).not.toContain("secret");
  });
});

describe("a backlog source", () => {
  const source = (site: string | null) => ({ kind: "jira" as const, key: "PLAT-1", url: site ? `https://${site}/browse/PLAT-1` : "", issueType: null });
  it("is one ticket per site; one that names no site is the same key's", () => {
    expect(sameSource(source(ACME), source(ACME))).toBe(true);
    expect(sameSource({ ...source(ACME), site: ACME }, source(ACME))).toBe(true);
    expect(sameSource(source(ACME), source(BETA))).toBe(false);
    expect(sameSource(source(null), source(BETA))).toBe(true);
  });
});
