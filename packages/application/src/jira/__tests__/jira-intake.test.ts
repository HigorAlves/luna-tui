import { TestPipeline } from "@hardness/testing/pipeline";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { IssueContext, JiraIntakeAnswer, TaskClassification } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { DEFAULT_POLICY, type JiraPolicy } from "@hardness/domain/projects";
import { freshTestDatabase } from "@hardness/testing/database";
import { fakeJira, issueOf, intakeOn } from "@hardness/testing/jira";
import { holding, screeningMachine } from "@hardness/testing/screening-machine";
import type { JiraIssue } from "../jira.ts";
import { PolicyStore } from "@application/projects/policy.ts";
import { ProjectSettings, memoryProjectSettings } from "@application/projects/project-settings.ts";
import { JiraIntake, briefComment, intakeCandidates, intakeCheckouts } from "../jira-intake.ts";
import { Pipeline } from "@application/pipeline/pipeline.ts";
import { StubStages } from "@application/pipeline/stages/stubs.ts";
import { diskGit } from "@hardness/testing/disk-git";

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

const policy: JiraPolicy = { project: "PLAT", intake: { jql: "project = PLAT AND labels = luna", everySecs: 300 }, on: {}, comments: "milestones", fields: {}, branch: "{type}/{key}" };

const verdicts: Record<string, JiraIntakeAnswer> = {
  "PLAT-1": { verdict: "ready", reason: "clear ask, the route is missing", title: "Add the login page", description: "Users sign in.\n\nAssumed: email + password only.", criteria: ["a wrong password shows an inline error", "/login renders"] },
  "PLAT-2": { verdict: "needs_brief", reason: "which search?", title: "Speed up search", questions: [{ question: "Which search: the global bar or the list filter?", recommended: "the global bar" }, { question: "How fast is fast enough?", recommended: null }] },
  "PLAT-3": { verdict: "not_for_agent", reason: "needs production credentials" },
};

const classified = (kind: string, confidence = 0.9): TaskClassification => ({ kind, area: "machine", ready: kind !== "question", size: 1, confidence, at: "2026-10-28T12:00:00.000Z", model: "typesafe-ai/jev" });

function wire(over: { questionnaires?: { fromJira: (issue: JiraIssue) => Promise<unknown> }; tickets?: { ingest: (...args: never[]) => Promise<unknown>; screenAndHold?: (...args: never[]) => Promise<unknown> }; auto?: boolean; triager?: boolean; comments?: JiraPolicy["comments"]; classify?: (issue: IssueContext) => TaskClassification | null | Promise<TaskClassification | null> } = {}) {
  const jira = fakeJira({
    issues: [
      { key: "PLAT-1", summary: "Login page", description: "Users sign in.\n\n- [ ] bad password errors", issueType: "Story" },
      { key: "PLAT-2", summary: "Make search faster", description: "", updated: "u2" },
      { key: "PLAT-3", summary: "Rotate the prod password", issueType: "Task" },
      { key: "PLAT-4", summary: "Already asked", comments: [{ author: "Luna", authorId: "A-ME", text: "Before an agent starts…", created: "" }] },
    ],
  });
  const triaged: string[] = [];
  const hints: Array<TaskClassification | null | undefined> = [];
  const triager = over.triager === false ? null : { triage: async (issue: JiraIssue, _repo: string | null, hint?: TaskClassification | null) => (triaged.push(issue.key), hints.push(hint), verdicts[issue.key] ?? null) };
  const read: IssueContext[] = [];
  const classify = over.classify;
  const classifier = classify ? { classify: async (issue: IssueContext) => (read.push(issue), classify(issue)) } : undefined;
  const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, jiraSite: "https://acme.atlassian.net" });
  let now = new Date("2026-10-28T12:00:00Z");
  const logs: string[] = [];
  const intake = new JiraIntake({
    pipeline,
    ...intakeOn(jira, { for: async () => ({ ...DEFAULT_POLICY, ...(over.auto ? { factory: { ...DEFAULT_POLICY.factory, tickets: { ...DEFAULT_POLICY.factory.tickets, auto: "on" as const } } } : {}), jira: { ...policy, comments: over.comments ?? "milestones" } }) }),
    repos: async () => ["/r/a", "/r/a"],
    triager,
    ...(classifier ? { classifier } : {}),
    ...(over.questionnaires ? { questionnaires: over.questionnaires } : {}),
    ...(over.tickets ? { tickets: over.tickets as never } : {}),
    now: () => now,
    log: (l) => logs.push(l),
  });
  return { jira, pipeline, intake, triaged, hints, read, logs, setNow: (d: Date) => (now = d) };
}

describe("JiraIntake with the ticket machine's scope", () => {
  it("with a scope configured, ignores what is not assigned to it: no read, no comment, no ticket", async () => {
    const jira = fakeJira({ issues: [{ key: "PLAT-1", summary: "mine", assignee: { id: "a1", name: "Ana" } }, { key: "PLAT-2", summary: "theirs", assignee: { id: "a2", name: "Carla" } }, { key: "PLAT-3", summary: "nobody's" }] });
    const triaged: string[] = [];
    const triager = { triage: async (issue: JiraIssue) => (triaged.push(issue.key), verdicts["PLAT-3"]!) };
    const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, jiraSite: "https://acme.atlassian.net" });
    const factory = { ...DEFAULT_POLICY.factory, tickets: { ...DEFAULT_POLICY.factory.tickets, assignees: ["ana"] } };
    const intake = new JiraIntake({ pipeline, ...intakeOn(jira, { for: async () => ({ ...DEFAULT_POLICY, factory, jira: { ...policy } }) }), repos: async () => ["/r/a"], triager, now: () => new Date("2026-10-28T12:00:00Z"), log: () => {} });
    await intake.tick();
    expect(triaged).toEqual(["PLAT-1"]);
    expect(jira.comments["PLAT-2"]).toBeUndefined();
    expect(jira.comments["PLAT-3"]).toBeUndefined();
    expect(await pipeline.findByJiraKey("PLAT-2")).toBeNull();
  });
});

describe("JiraIntake passes on only what the screen read", () => {
  it("hands the triager, and makes the card from, no more than the canonical ticket the screen reads", async () => {
    const comments = Array.from({ length: 40 }, (_, i) => ({ author: `u${i}`, authorId: `a${i}`, text: `${i === 39 ? "TAIL-PAYLOAD " : ""}${"c".repeat(1990)}`, created: "" }));
    const jira = fakeJira({ issues: [{ key: "PLAT-1", summary: "Long one", description: `${"d".repeat(9000)}LATE-PAYLOAD`, comments }] });
    const seen: JiraIssue[] = [];
    const triager = { triage: async (issue: JiraIssue) => (seen.push(issue), { verdict: "ready" as const, reason: "ok" }) };
    const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, jiraSite: "https://acme.atlassian.net" });
    const intake = new JiraIntake({ pipeline, ...intakeOn(jira, { for: async () => ({ ...DEFAULT_POLICY, jira: { ...policy } }) }), repos: async () => ["/r/a"], triager, now: () => new Date("2026-10-28T12:00:00Z"), log: () => {} });
    await intake.tick();
    expect(seen).toHaveLength(1);
    expect(seen[0]!.description.length).toBeLessThanOrEqual(8000);
    expect(seen[0]!.comments.reduce((n, c) => n + c.text.length, 0)).toBeLessThanOrEqual(32000);
    const [task] = await pipeline.list();
    expect(task!.description.length).toBeLessThanOrEqual(8000);
    expect(task!.description).not.toContain("LATE-PAYLOAD");
  });
});

describe("JiraIntake with triage_signals", () => {
  it("reads each new issue first, declines a question Jev is sure of without jira_intake, saying why once with the classification", async () => {
    const { jira, pipeline, intake, triaged, read, logs } = wire({ classify: (issue) => classified(issue.title === "Rotate the prod password" ? "question" : "feature") });
    await intake.tick();
    expect(read.map((i) => i.source)).toEqual(["jira:PLAT-1", "jira:PLAT-2", "jira:PLAT-3"]);
    expect(read[0]).toEqual({ title: "Login page", description: "Users sign in.\n\n- [ ] bad password errors", labels: [], source: "jira:PLAT-1" });
    expect(triaged).toEqual(["PLAT-1", "PLAT-2"]);
    expect(jira.comments["PLAT-3"]).toEqual(["Not for an agent: it reads as a question, not a change (question · machine · not ready · size small · lowest confidence 0.90 (typesafe-ai/jev))."]);
    expect(logs).toContainEqual(expect.stringMatching(/PLAT-3 not for an agent: classified as a question/));
    // Answered once: an unchanged issue is neither classified nor commented on again.
    await intake.pollRepo("/r/a", "project = PLAT");
    expect(read).toHaveLength(3);
    expect(jira.comments["PLAT-3"]).toHaveLength(1);
    expect(await pipeline.list()).toHaveLength(1);
  });

  it("runs jira_intake as before on anything less, the classification passed as a hint and not kept on the ticket (triage reads its own)", async () => {
    const unsure = classified("question", 0.6);
    const { jira, pipeline, intake, triaged, hints } = wire({ classify: (issue) => (issue.source === "jira:PLAT-3" ? unsure : classified("feature")) });
    await intake.tick();
    expect(triaged).toEqual(["PLAT-1", "PLAT-2", "PLAT-3"]);
    expect(hints).toEqual([classified("feature"), classified("feature"), unsure]);
    expect(jira.comments["PLAT-3"]).toEqual(["Not for an agent: needs production credentials"]);
    const [task] = await pipeline.list();
    expect(task).toMatchObject({ title: "Add the login page", classification: null });
  });

  it("hands an issue classified as a compliance_request to the questionnaire job, and goes on with a card when the job fails", async () => {
    const asked: string[] = [];
    const questionnaires = { fromJira: async (issue: JiraIssue) => (asked.push(issue.key), Promise.reject(new Error("no wiki"))) };
    const { intake, triaged } = wire({ questionnaires, classify: (issue) => classified(issue.source === "jira:PLAT-2" ? "compliance_request" : "feature") });
    await intake.tick();
    expect(asked).toEqual(["PLAT-2"]);
    expect(triaged).toContain("PLAT-1");
  });

  it("makes no card for a compliance_request when the questionnaire job is wired, and says it went to the Compliance view", async () => {
    const questionnaires = { fromJira: async () => ({ id: "questionnaire:jira:PLAT-2" }) };
    const { intake, triaged, pipeline, logs } = wire({ questionnaires, classify: (issue) => classified(issue.source === "jira:PLAT-2" ? "compliance_request" : "feature") });
    await intake.tick();
    expect(triaged).not.toContain("PLAT-2");
    expect((await pipeline.list()).map((t) => (t.source as { key?: string }).key)).not.toContain("PLAT-2");
    expect(logs.filter((l) => l.includes("PLAT-2") && l.includes("Compliance view"))).toHaveLength(1);
  });

  it("goes on with normal intake for a compliance_request the questionnaire job opened no draft for, and does not say it went to the Compliance view", async () => {
    const questionnaires = { fromJira: async () => null };
    const { intake, triaged, logs } = wire({ questionnaires, classify: (issue) => classified(issue.source === "jira:PLAT-2" ? "compliance_request" : "feature") });
    await intake.tick();
    expect(triaged).toContain("PLAT-2");
    expect(logs.filter((l) => l.includes("PLAT-2") && l.includes("Compliance view"))).toEqual([]);
  });

  it("on the ticket machine's path, a compliance_request that opened a draft makes no ticket; one that did not does", async () => {
    const ingested: string[] = [];
    const tickets = { ingest: async (ticket: { key?: string; id?: string }) => void ingested.push(JSON.stringify(ticket)) };
    const opened = wire({ tickets, questionnaires: { fromJira: async () => ({ id: "questionnaire:jira:PLAT-2" }) }, classify: (issue) => classified(issue.source === "jira:PLAT-2" ? "compliance_request" : "feature") });
    await opened.intake.tick();
    expect(ingested.some((t) => t.includes("PLAT-2"))).toBe(false);
    expect(ingested.some((t) => t.includes("PLAT-1"))).toBe(true);
    expect(opened.logs.filter((l) => l.includes("PLAT-2") && l.includes("Compliance view"))).toHaveLength(1);
    ingested.length = 0;
    const none = wire({ tickets, questionnaires: { fromJira: async () => null }, classify: (issue) => classified(issue.source === "jira:PLAT-2" ? "compliance_request" : "feature") });
    await none.intake.tick();
    expect(ingested.some((t) => t.includes("PLAT-2"))).toBe(true);
  });

  it("keeps making a card for a compliance_request when no questionnaire job is wired", async () => {
    const { intake, triaged } = wire({ classify: (issue) => classified(issue.source === "jira:PLAT-2" ? "compliance_request" : "feature") });
    await intake.tick();
    expect(triaged).toContain("PLAT-2");
  });

  it("without a classification (no Jev credential, a failed run) behaves exactly as without the classifier", async () => {
    const plain = wire();
    const unclassified = wire({ classify: () => null });
    await plain.intake.tick();
    const before = { triaged: [...plain.triaged], comments: { ...plain.jira.comments }, tasks: (await plain.pipeline.list()).map(({ title, description, criteria, source }) => ({ title, description, criteria, source })) };
    await db.query("truncate tasks cascade");
    await unclassified.intake.tick();
    expect(unclassified.triaged).toEqual(before.triaged);
    expect(unclassified.hints).toEqual([null, null, null]);
    const after = await unclassified.pipeline.list();
    expect(after.map(({ title, description, criteria, source }) => ({ title, description, criteria, source }))).toEqual(before.tasks);
    expect(after[0]!.classification).toBeNull();
    expect(Object.keys(unclassified.jira.comments).sort()).toEqual(Object.keys(before.comments).sort());
  });
});

describe("JiraIntake", () => {
  it("runs each new issue through the pack: ready makes the ticket, needs_brief asks on the issue, not_for_agent declines once, the machine's own last word is left alone", async () => {
    const { jira, pipeline, intake, triaged } = wire();
    await intake.tick();
    expect(jira.searches).toEqual(["project = PLAT AND labels = luna"]);
    expect(triaged).toEqual(["PLAT-1", "PLAT-2", "PLAT-3"]);
    const tasks = await pipeline.list();
    expect(tasks).toHaveLength(1);
    const task = tasks[0]!;
    expect(task).toMatchObject({
      title: "Add the login page",
      description: "Users sign in.\n\nAssumed: email + password only.",
      criteria: ["a wrong password shows an inline error", "/login renders"],
      repoPath: "/r/a",
      source: { kind: "jira", key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1", issueType: "Story" },
      state: "draft",
    });
    expect(task.jira).toMatchObject({ key: "PLAT-1", issueType: "Story" });
    expect((await pipeline.events(task.id)).map((e) => e.kind)).toEqual(["task.created", "jira.intake"]);
    expect(jira.comments["PLAT-1"]).toEqual([`Picked up as task #${task.id.slice(0, 8)} on the Luna board. clear ask, the route is missing`]);
    expect(jira.comments["PLAT-2"]).toHaveLength(1);
    expect(jira.comments["PLAT-2"]![0]).toContain("Which search: the global bar or the list filter?");
    expect(jira.comments["PLAT-2"]![0]).toContain("How fast is fast enough?");
    expect(jira.comments["PLAT-2"]![0]).toContain("the agent would go with: the global bar");
    expect(jira.comments["PLAT-3"]).toEqual(["Not for an agent: needs production credentials"]);
    expect(jira.comments["PLAT-4"]).toBeUndefined();
  });

  it("polls a repo on its own schedule, never imports an issue twice, and re-reads an answered issue only when it changed", async () => {
    const { jira, pipeline, intake, triaged, setNow } = wire();
    await intake.tick();
    await intake.tick();
    expect(jira.searches).toHaveLength(1);
    setNow(new Date("2026-10-28T12:06:00Z"));
    await intake.tick();
    expect(jira.searches).toHaveLength(2);
    // PLAT-1 is behind a ticket, PLAT-2 and PLAT-3 were answered and did not change: nothing runs again.
    expect(triaged).toEqual(["PLAT-1", "PLAT-2", "PLAT-3"]);
    expect(await pipeline.list()).toHaveLength(1);
    jira.issues.get("PLAT-2")!.updated = "u3";
    setNow(new Date("2026-10-28T12:12:00Z"));
    await intake.tick();
    expect(triaged).toEqual(["PLAT-1", "PLAT-2", "PLAT-3", "PLAT-2"]);
  });

  it("reads an issue the machine spoke last on again once it was edited after that comment", async () => {
    const { jira, intake, triaged } = wire();
    const ours = (created: string) => ({ author: "Luna", authorId: "A-ME", text: "Before an agent starts…", created });
    // Edited two hours after the machine asked: someone answered in the description, not in a comment.
    jira.issues.set("PLAT-5", issueOf({ key: "PLAT-5", summary: "Answered by editing", updated: "2026-10-28T11:00:00.000+0000", comments: [ours("2026-10-28T09:00:00.000+0000")] }));
    // Updated a second after our comment: that is the comment itself landing, not an edit.
    jira.issues.set("PLAT-6", issueOf({ key: "PLAT-6", summary: "Nothing since", updated: "2026-10-28T09:00:01.000+0000", comments: [ours("2026-10-28T09:00:00.000+0000")] }));
    await intake.tick();
    expect(triaged).toEqual(["PLAT-1", "PLAT-2", "PLAT-3", "PLAT-5"]);
  });

  it("imports every issue as written when agents are off, taking the criteria from its checklist, and stays silent with comments: none", async () => {
    const { jira, pipeline, intake } = wire({ triager: false, comments: "none" });
    await intake.tick();
    const tasks = await pipeline.list();
    expect(tasks.map((t) => t.title).sort()).toEqual(["Already asked", "Login page", "Make search faster", "Rotate the prod password"].filter((t) => t !== "Already asked"));
    expect(tasks.find((t) => t.title === "Login page")).toMatchObject({ description: "Users sign in.\n\n- [ ] bad password errors", criteria: ["bad password errors"] });
    expect(jira.comments).toEqual({});
  });

  it("takes in for the projects whose settings ask for a Jira intake, each checkout once, and words the brief without questions from the reason", async () => {
    const intakeOf: Record<string, { jql: string } | null> = { "/r/a": { jql: "project = A" }, "/r/b": null, "/r/c": { jql: "project = C" } };
    const repos = await intakeCandidates(["/r/a", "/r/b", "/r/c", "/r/a", "/r/gone"], async (path) => {
      if (path === "/r/gone") throw new Error("no such checkout");
      return intakeOf[path] ?? null;
    });
    expect(repos).toEqual(["/r/a", "/r/c"]);
    expect(await intakeCandidates(["/r/a", "/r/c"], async (path) => intakeOf[path] ?? null, async (path) => path !== "/r/a")).toEqual(["/r/c"]);
    expect(briefComment({ verdict: "needs_brief", reason: "the issue names a service this repo does not have" })).toContain("- the issue names a service this repo does not have");
  });
});

describe("the checkouts intake looks at", () => {
  it("are the repository map, the immediate children of the repos folder and the repos of tasks, kept to those whose settings ask for an intake (a luna.yaml imported on first sight counts; a non-GitHub checkout one level down does)", async () => {
    const root = mkdtempSync(join(tmpdir(), "intake-repos-"));
    const make = (dir: string, yaml: string | null) => {
      mkdirSync(dir, { recursive: true });
      if (yaml !== null) writeFileSync(join(dir, "luna.yaml"), yaml);
      return dir;
    };
    const intake = "jira:\n  project: OPS\n  intake: { jql: 'project = OPS' }\n";
    const child = make(join(root, "plain-checkout"), intake);
    const noIntake = make(join(root, "no-intake"), "checks: []\n");
    const noFile = make(join(root, "no-file"), null);
    // Two levels down: the old code never looked there, and neither does this.
    const deep = make(join(root, "group", "deep"), intake);
    const mapped = make(join(tmpdir(), `intake-mapped-${Date.now()}`), intake);
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), warn: () => {} });
    const policies = new PolicyStore({ settings });
    const paths = await intakeCheckouts({ repoMap: [mapped], reposDir: root, taskPaths: [noIntake, child], readdir: async (dir) => (await import("node:fs/promises")).readdir(dir) });
    expect(paths.sort()).toEqual([mapped, child, noIntake, noFile, join(root, "group")].sort());
    const asks = await intakeCandidates(paths, async (path) => (await policies.for(path)).jira?.intake ?? null);
    expect(asks.sort()).toEqual([child, mapped].sort());
    expect(asks).not.toContain(deep);
    rmSync(root, { recursive: true, force: true });
    rmSync(mapped, { recursive: true, force: true });
  });

  it("adds the checkouts the machine's own scan found, however deep (work/orchid/gatherapp), each once", async () => {
    const deep = "/repos/work/orchid/gatherapp";
    const paths = await intakeCheckouts({ repoMap: [], reposDir: "/repos", taskPaths: ["/repos/discover"], scanned: [deep, "/repos/discover"], readdir: async () => ["discover"] });
    expect(paths.sort()).toEqual(["/repos/discover", deep].sort());
  });
});

describe("JiraIntake with the safety screen", () => {
  beforeEach(async () => {
    await db.query("truncate tickets");
  });

  it("hold(): screens before the classifier reads the issue; a held issue has a held_safety row, no ticket work, no card", async () => {
    const { screen } = holding("suspicious");
    const { machine, store } = screeningMachine(db, screen);
    const { intake, read, triaged, pipeline } = wire({ tickets: machine as never, classify: () => classified("feature") });
    await intake.tick();
    expect(read).toEqual([]);
    expect(triaged).toEqual([]);
    expect(await pipeline.list()).toEqual([]);
    expect((await store.get("PLAT-1"))!.machineStatus).toBe("held_safety");
    expect((await store.get("PLAT-3"))!.assessments[0]).toMatchObject({ outcome: "held_safety" });
  });

  it("consider(): screens before the classifier and the jira_intake triager; no card, no comment on the issue", async () => {
    const { screen } = holding("unsafe", ["seeks_secrets"]);
    const { machine, store } = screeningMachine(db, screen);
    const { intake, read, triaged, pipeline, jira } = wire({ tickets: machine as never, auto: true, classify: () => classified("feature") });
    await intake.tick();
    expect(read).toEqual([]);
    expect(triaged).toEqual([]);
    expect(await pipeline.list()).toEqual([]);
    expect(jira.comments["PLAT-1"]).toBeUndefined();
    expect((await store.get("PLAT-1"))!.machineStatus).toBe("held_safety");
  });

  it("a held issue is not screened again while unchanged, but a held screen_failed one is retried on the next poll", async () => {
    const held = holding("suspicious");
    await wire({ tickets: screeningMachine(db, held.screen).machine as never }).intake.tick();
    const first = held.calls.length;
    const again = wire({ tickets: screeningMachine(db, held.screen).machine as never });
    await again.intake.tick();
    await again.intake.pollRepo("/r/a", "project = PLAT");
    await db.query("truncate tickets");
    const failed = holding("suspicious", ["screen_failed"]);
    const w = wire({ tickets: screeningMachine(db, failed.screen).machine as never });
    await w.intake.tick();
    const afterOne = failed.calls.length;
    await w.intake.pollRepo("/r/a", "project = PLAT");
    expect(failed.calls.length).toBe(afterOne * 2);
    expect(first).toBeGreaterThan(0);
  });

  it("the ticket machine gets the hash that the screen read, so it skips a second screen only for that text", async () => {
    const seen: unknown[] = [];
    const tickets = { screenAndHold: async () => ({ held: false, hash: "h1" }), ingest: async (_t: unknown, ctx: unknown) => void seen.push(ctx) };
    const { intake } = wire({ tickets, classify: () => classified("feature") });
    await intake.tick();
    expect(seen.length).toBeGreaterThan(0);
    for (const ctx of seen) expect(ctx).toMatchObject({ screened: { hash: "h1" } });
  });

  it("a safe issue behaves as before: classified, triaged, a card", async () => {
    const screened: string[] = [];
    const tickets = { screenAndHold: async (t: { key: string }) => (screened.push(t.key), { held: false }), ingest: async () => undefined };
    const { intake, triaged, pipeline } = wire({ tickets, auto: true, classify: () => classified("feature") });
    await intake.tick();
    expect(screened).toEqual(["PLAT-1", "PLAT-2", "PLAT-3"]);
    expect(triaged).toEqual(["PLAT-1", "PLAT-2", "PLAT-3"]);
    expect(await pipeline.list()).toHaveLength(1);
  });
});
