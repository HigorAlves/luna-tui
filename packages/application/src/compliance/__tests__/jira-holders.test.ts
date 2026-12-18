// The other holders of a Jira client, over several sites: incidents, a postmortem's action items and questionnaires.
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { ComplianceDraft } from "@hardness/contracts";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { ACME, BETA, issueOf, siteSet } from "@hardness/testing/jira";
import { IncidentJob, fromJiraIssue } from "../incidents.ts";
import { questionnaireWriters } from "../compliance-writers.ts";
import { JiraError } from "@application/jira/jira.ts";
import { jiraActionsWriter } from "../jira-actions.ts";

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
