// What the database answers about a Jira issue: which task holds it, on which site, and when a refresh moves the task's seq.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { bareLink } from "@hardness/domain/jira";
import { Pipeline } from "../pipeline.ts";
import { StubStages } from "../stages/stubs.ts";

const ACME = "acme.atlassian.net";
const BETA = "beta.atlassian.net";
let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
});
const pipelineOn = (sites: string[]) => new TestPipeline(db, new StubStages().runnerFor, { inline: true, jiraSites: () => sites });
const seqOf = async (id: string): Promise<string> => ((await db.query("select seq from tasks where id = $1", [id])) as [{ seq: string }])[0].seq;

describe("findByJiraKey", () => {
  it("tells one key on two sites apart, by the link's site, by its url and by an intake source's", async () => {
    const pipeline = pipelineOn([ACME, BETA]);
    const acme = await pipeline.createTask({ title: "a", jira: bareLink("PLAT-1", `https://${ACME}/browse/PLAT-1`) });
    const beta = await pipeline.createTask({ title: "b", source: { kind: "jira", key: "PLAT-1", url: `https://${BETA}/browse/PLAT-1`, issueType: null } });
    expect((await pipeline.findByJiraKey("PLAT-1", ACME))?.id).toBe(acme.id);
    expect((await pipeline.findByJiraKey("PLAT-1", BETA))?.id).toBe(beta.id);
    expect(await pipeline.findByJiraKey("PLAT-1", "gone.atlassian.net")).toBeNull();
    expect((await pipeline.findByJiraKey("PLAT-1"))?.id).toBe(beta.id);
    // A row from before sites.
    await db.query(`update tasks set jira = jira - 'site' where id = $1`, [acme.id]);
    expect((await pipeline.findByJiraKey("PLAT-1", ACME))?.id).toBe(acme.id);
    expect((await pipeline.findByJiraKey("PLAT-1", BETA))?.id).toBe(beta.id);
  });

  it("lets a row that names no site hold its key on every one", async () => {
    const pipeline = pipelineOn([ACME, BETA]);
    const notch = await pipeline.createTask({ title: "n", source: { kind: "notch", ref: "LUNA-1", id: "x", jiraKey: "PLAT-9" } });
    expect((await pipeline.findByJiraKey("PLAT-9", BETA))?.id).toBe(notch.id);
  });
});

describe("a new ticket's link", () => {
  it("is a bare key's only with one site, and a full address's own site with several", async () => {
    expect((await pipelineOn([ACME]).createTask({ title: "PLAT-3 x" })).jira).toMatchObject({ key: "PLAT-3", site: ACME });
    expect((await pipelineOn([ACME, BETA]).createTask({ title: "PLAT-3 x" })).jira).toBeNull();
    expect((await pipelineOn([ACME, BETA]).createTask({ title: "x", description: `https://${BETA}/browse/OPS-4` })).jira).toMatchObject({ key: "OPS-4", site: BETA });
  });
});

describe("setJira", () => {
  it("keeps the task's seq when only the sync time changed, and moves it when something shows", async () => {
    const pipeline = pipelineOn([ACME]);
    const task = await pipeline.createTask({ title: "PLAT-3 x" });
    await pipeline.setJira(task.id, { ...task.jira!, status: "To Do", blocked: { wanted: "Done", current: null, why: "x", at: "t" }, syncedAt: "2026-12-01T00:00:00Z" });
    const seq = await seqOf(task.id);
    const row = await pipeline.get(task.id);
    const again = await pipeline.setJira(task.id, { ...row.jira!, syncedAt: "2026-12-01T00:05:00Z" });
    expect(await seqOf(task.id)).toBe(seq);
    expect(String(again.seq)).toBe(seq);
    expect(again.updatedAt).toEqual(row.updatedAt);
    await pipeline.setJira(task.id, { ...row.jira!, status: "Done" });
    expect(await seqOf(task.id)).not.toBe(seq);
    const gone = await pipeline.setJira(task.id, null);
    expect(gone.jira).toBeNull();
    const at = await seqOf(task.id);
    await pipeline.setJira(task.id, null);
    expect(await seqOf(task.id)).toBe(at);
  });
});
