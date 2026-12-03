// A loop that is stopped, disabled or given another credential while a pass is under way: the pass writes nothing more, the next run does its work once,
// and what the loop remembers (issues it answered, issues it declined) is still known. Every fake hangs where a real call would be slow.
import { describe, expect, it } from "vitest";

import { fakeGitHub } from "@hardness/testing/github";
import { DomainLoops } from "@application/projects/domain-loops.ts";
import { Fence } from "@application/ops/fence.ts";
import { hotPort } from "@application/ops/hot-port.ts";
import { GitHubIntake } from "@application/github/intake.ts";
import { JiraSites, oneSite } from "../jira-sites.ts";
import { JiraIntake } from "../jira-intake.ts";
import { JiraSync } from "../jira-sync.ts";
import { JiraWatch } from "../jira-watch.ts";
import { PrWatch } from "@application/github/pr-watch.ts";
import { GitHubPulls } from "@application/github/pulls.ts";
import { SlackInbox } from "@application/slack/slack-inbox.ts";

const tick = (ms = 15) => new Promise((resolve) => setTimeout(resolve, ms));
/** The Jira loops over one site, whose client a test gives. */
// biome-ignore lint/suspicious/noExplicitAny: a test's fakes, as small as it needs them
type Given = any;
const siteAnd = (jira: Given) => oneSite("acme.atlassian.net", jira);
const jiraIntakeOf = (given: Given) => {
  const sites = siteAnd(given.jira);
  return new JiraIntake(Object.assign(given, { sites, mapping: { for: given.policies.for, siteOf: async () => ({ site: sites.list()[0]! }) } }));
};
const jiraWatchOf = (given: Given) => new JiraWatch(Object.assign(given, { sites: siteAnd(given.jira) }));
/** `enabled` and `configured` are read at each use. */
const jiraSyncOf = (given: Given) => {
  const on = Object.getOwnPropertyDescriptor(given, "enabled");
  const options = { ...given, enabled: () => Boolean(on?.get ? on.get.call(given) : on?.value) };
  const credential = { id: "c", site: "acme.atlassian.net", email: "", token: "t", cloudId: null, tokenExpiresAt: null };
  options.sites = new JiraSites({ credentials: { list: () => (options.configured === false ? [] : [credential]) }, connect: () => given.jira });
  return new JiraSync(options);
};

/** A call that hangs while held, and can be let go. */
function gate() {
  let open!: () => void;
  let held = Promise.resolve();
  return { hold: () => void (held = new Promise((resolve) => (open = resolve))), release: () => open(), wait: () => held };
}
const issue = (key: string) => ({ key, url: `https://acme.atlassian.net/browse/${key}`, summary: key, description: "", status: "To Do", statusCategory: "new", issueType: "Task", priority: null, dueAt: null, labels: [], updated: "2026-01-01T00:00:00Z", reporter: null, assignee: null, components: [], comments: [] });

function jiraIntake(verdict: "ready" | "not_for_agent" = "ready") {
  const slow = gate();
  const made: string[] = [];
  const comments: string[] = [];
  let triaged = 0;
  const jira = { search: async () => ({ issues: [issue("PLAT-1")], nextPageToken: null }), comment: async (key: string) => void comments.push(key), me: async () => ({ accountId: "me" }) };
  const intake = jiraIntakeOf({
    pipeline: { findByJiraKey: async (key: string) => (made.includes(key) ? { id: "t" } : null), createTask: async (input: { source: { key: string } }) => (made.push(input.source.key), { id: "task0000" }), record: async () => {} },
    jira, policies: { for: async () => ({ jira: { intake: { jql: "x", everySecs: 0 }, comments: "milestones" }, decisions: {} }) },
    triager: { triage: async () => (triaged++, await slow.wait(), { verdict, reason: "r" }) }, repos: async () => ["/r"], tickMs: 20, log: () => {},
  } as never);
  return { intake, slow, made, comments, triaged: () => triaged };
}

describe("JiraIntake", () => {
  it("rotated while the pack reads an issue: one run of the pack, one card, one comment", async () => {
    const { intake, slow, made, comments, triaged } = jiraIntake();
    slow.hold();
    intake.start();
    await tick();
    intake.stop();
    intake.start();
    await tick(60);
    expect(triaged()).toBe(1);
    slow.release();
    await intake.settled();
    await tick(80);
    intake.stop();
    expect([made, comments]).toEqual([["PLAT-1"], ["PLAT-1"]]);
  });

  it("disabled while the pack reads an issue: no card, no comment, and the issue is taken up once it is on again", async () => {
    const { intake, slow, made, comments } = jiraIntake();
    slow.hold();
    intake.start();
    await tick();
    intake.stop();
    slow.release();
    await intake.settled();
    expect([made, comments]).toEqual([[], []]);
    intake.start();
    await tick(40);
    intake.stop();
    expect([made, comments]).toEqual([["PLAT-1"], ["PLAT-1"]]);
  });

  it.each(["createTask", "record"] as const)("stopped during %s: the card is there, and the issue hears nothing from a loop that is off", async (at) => {
    const { intake, slow, made, comments } = jiraIntake();
    const { pipeline } = (intake as unknown as { options: { pipeline: Record<string, (...args: unknown[]) => Promise<unknown>> } }).options;
    const call = pipeline[at]!;
    pipeline[at] = async (...args) => (slow.hold(), await slow.wait(), call(...args));
    intake.start();
    await tick();
    intake.stop();
    slow.release();
    await intake.settled();
    expect([made, comments]).toEqual([["PLAT-1"], []]);
  });

  it("goes on with the other repositories while one hangs, and takes that one up by itself once it ends", async () => {
    const slow = gate();
    const searched: string[] = [];
    const intake = jiraIntakeOf({
      pipeline: {}, policies: { for: async (repo: string) => ({ jira: { intake: { jql: repo, everySecs: 0 }, comments: "none" }, decisions: {} }) }, triager: null, repos: async () => ["/slow", "/fast"], tickMs: 20, log: () => {},
      jira: { search: async (jql: string) => (searched.push(jql), jql === "/slow" && (await slow.wait()), { issues: [], nextPageToken: null }), me: async () => ({ accountId: "me" }) },
    } as never);
    slow.hold();
    intake.start();
    await tick(90);
    expect(searched.filter((jql) => jql === "/slow")).toHaveLength(1);
    expect(searched.filter((jql) => jql === "/fast").length).toBeGreaterThan(1);
    slow.release();
    await tick(60);
    expect(searched.filter((jql) => jql === "/slow").length).toBeGreaterThan(1);
    intake.stop();
  });

  it("declines an issue once, however often it is turned off and on", async () => {
    const { intake, comments } = jiraIntake("not_for_agent");
    for (let i = 0; i < 4; i++) {
      intake.start();
      await tick(30);
      intake.stop();
      await intake.settled();
    }
    expect(comments).toEqual(["PLAT-1"]);
  });

  it("starts with the account it is now: who the machine is and each repository's schedule are asked again", async () => {
    const { intake, triaged } = jiraIntake("not_for_agent");
    const asked: string[] = [];
    (intake as unknown as { options: { repos: () => Promise<string[]> } }).options.repos = async () => (asked.push("x"), ["/r"]);
    intake.start();
    await tick();
    intake.stop();
    await intake.settled();
    const before = asked.length;
    intake.start();
    await tick();
    intake.stop();
    expect(asked.length).toBeGreaterThan(before);
    expect(triaged()).toBe(1);
  });
});

describe("GitHubIntake", () => {
  function github(kind: "question" | "feature") {
    const slow = gate();
    const made: number[] = [];
    const comments: number[] = [];
    let read = 0;
    const intake = new GitHubIntake({
      pipeline: { findBySource: async (_: string, n: number) => (made.includes(n) ? { id: "t" } : null), createTask: async (input: { source: { number: number } }) => (made.push(input.source.number), { id: "t" }) },
      github: fakeGitHub({ listReadyIssues: async () => [{ number: 7, title: "q?", body: "", url: "u", labels: [] }] as never, commentOnIssue: async (_: string, n: number) => void comments.push(n) }),
      repos: ["o/a"], label: "l", intervalMs: 20,
      classifier: { classify: async () => (read++, await slow.wait(), { kind, area: "x", ready: false, size: 1, confidence: 0.99, at: "", model: "jev" }) },
    } as never);
    return { intake, slow, made, comments, read: () => read };
  }

  it("rotated while an issue is classified: one read, one card", async () => {
    const { intake, slow, made, read } = github("feature");
    slow.hold();
    intake.start();
    await tick();
    intake.stop();
    intake.start();
    await tick(60);
    expect(read()).toBe(1);
    slow.release();
    await tick(80);
    intake.stop();
    expect(made).toEqual([7]);
  });

  it("disabled while an issue is classified: no card and no comment", async () => {
    for (const kind of ["feature", "question"] as const) {
      const { intake, slow, made, comments } = github(kind);
      slow.hold();
      intake.start();
      await tick();
      intake.stop();
      slow.release();
      await intake.settled();
      expect([made, comments], kind).toEqual([[], []]);
    }
  });

  it("declines an issue once, however often it is turned off and on, and one poll is under way at a time", async () => {
    const { intake, comments, slow, read } = github("question");
    for (let i = 0; i < 4; i++) {
      intake.start();
      await tick(30);
      intake.stop();
      await intake.settled();
    }
    expect(comments).toEqual([7]);
    const fresh = github("feature");
    fresh.slow.hold();
    fresh.intake.start();
    await tick(90);
    expect(fresh.read()).toBe(1);
    fresh.slow.release();
    fresh.intake.stop();
    void slow;
    void read;
  });
});

describe("JiraWatch", () => {
  it("stopped while an issue is read: nothing is written, published, recorded or retried, and it may start again", async () => {
    const slow = gate();
    const wrote: string[] = [];
    const task = { id: "t1", state: "implementing", jira: { key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1", issueType: null, status: "To Do", priority: null, dueAt: null, syncedAt: null, blocked: { wanted: "Done", current: null, why: "x", at: "" } } };
    const watch = jiraWatchOf({
      pipeline: { get: async () => task, list: async () => [task], setJira: async () => (wrote.push("setJira"), task), record: async () => void wrote.push("record") },
      jira: { me: async () => ({ timeZone: null }), issue: async () => (await slow.wait(), { ...issue("PLAT-1"), status: "Done", statusCategory: "done" }) },
      intervalMs: 20, publish: () => void wrote.push("publish"), retryBlocked: async () => void wrote.push("retry"), tickets: { handle: async () => void wrote.push("tickets") }, warn: (line: string) => void wrote.push(line),
    } as never);
    slow.hold();
    watch.start();
    await tick();
    watch.stop();
    slow.release();
    await watch.settled();
    expect(wrote).toEqual([]);
    watch.start();
    await tick(10);
    watch.stop();
    expect(wrote).toContain("setJira");
  });
});

function inbox(over: Record<string, unknown> = {}) {
  const slow = gate();
  const saved: unknown[] = [];
  const store = { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: unknown[]) => void saved.push(rows), item: async () => null, untriaged: async () => [], addWatch: async () => (saved.push("watch"), {}), prune: async () => (saved.push("prune"), { items: 0, runs: 0 }) };
  const inbox = new SlackInbox({
    slack: { me: async () => (await slow.wait(), { id: "U1", name: "ada" }), searchMentions: async () => ({ hits: [], nextCursor: null }), usergroups: async () => [], conversations: async () => [], history: async () => [] }, triager: null, store, intervalMs: 3_600_000, publish: () => {}, findTask: async () => null, linkPr: () => null,
    createTask: async () => ({}), markRead: false, rulesPath: "/r", socketToken: "x", scope: "all", files: { read: async () => "", write: async () => {} }, ...over,
  } as never);
  return { inbox, slow, saved };
}

describe("what was done is recorded, though the loop was stopped meanwhile", () => {
  it("JiraWatch: a move to Done that reached the task is recorded and published, or it would never be told", async () => {
    const slow = gate();
    const wrote: string[] = [];
    const task = { id: "t1", state: "implementing", jira: { key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1", issueType: null, status: "To Do", priority: null, dueAt: null, syncedAt: null, blocked: null } };
    const watch = jiraWatchOf({
      pipeline: { get: async () => task, list: async () => [task], setJira: async () => (slow.hold(), await slow.wait(), wrote.push("setJira"), task), record: async (_: string, kind: string) => void wrote.push(kind) },
      jira: { me: async () => ({ timeZone: null }), issue: async () => ({ ...issue("PLAT-1"), status: "Done", statusCategory: "done" }) }, intervalMs: 60_000, publish: () => void wrote.push("publish"), warn: () => {},
    } as never);
    watch.start();
    await tick();
    watch.stop();
    slow.release();
    await watch.settled();
    expect(wrote).toEqual(["setJira", "publish", "jira.moved"]);
  });

  it.each(["comment", "transition"] as const)("JiraSync: a %s that was sent is recorded, or it would be sent again", async (what) => {
    const slow = gate();
    const wrote: string[] = [];
    const state = { enabled: true };
    const task = { id: "t1", state: "implementing", repoPath: "/r", source: null, jira: { key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1", issueType: null, status: "To Do", priority: null, dueAt: null, syncedAt: null, blocked: null } };
    const send = (name: string) => async () => (slow.hold(), await slow.wait(), void wrote.push(name));
    const sync = jiraSyncOf({
      pipeline: { get: async () => task, events: async () => [], stageRuns: async () => [], artifacts: async () => [], record: async (_: string, kind: string) => void wrote.push(kind), setJira: async () => (wrote.push("setJira"), task), policyFor: async () => ({ jira: { on: what === "transition" ? { implementing: "Doing" } : {}, comments: what === "comment" ? "milestones" : "none", fields: {} } }) },
      jira: { issue: async () => issue("PLAT-1"), transitions: async () => [{ id: "1", name: "x", to: { name: "Doing", categoryKey: null } }], transition: send("transition"), comment: send("comment") },
      get enabled() {
        return state.enabled;
      },
    } as never);
    const event = what === "comment" ? { taskId: "t1", kind: "stage.finished", payload: { detail: { prUrl: "https://github.com/o/a/pull/7" } } } : { taskId: "t1", kind: "transition", payload: { from: "plan", to: "implementing" } };
    const reaction = sync.handle(event as never);
    await tick();
    state.enabled = false;
    slow.release();
    await reaction;
    expect(wrote).toEqual(what === "comment" ? ["comment", "jira.commented"] : ["transition", "setJira", "jira.transitioned"]);
  });

  it("JiraIntake: the card's own record is kept, and the issue still hears nothing from a loop that is off", async () => {
    const { intake, slow, comments } = jiraIntake();
    const recorded: string[] = [];
    const { pipeline } = (intake as unknown as { options: { pipeline: Record<string, (...args: never[]) => Promise<unknown>> } }).options;
    const createTask = pipeline.createTask!;
    pipeline.createTask = async (...args) => (slow.hold(), await slow.wait(), createTask(...args));
    pipeline.record = async (_id: never, kind: never) => void recorded.push(kind);
    intake.start();
    await tick();
    intake.stop();
    slow.release();
    await intake.settled();
    expect([recorded, comments]).toEqual([["jira.intake"], []]);
  });

  it("SlackInbox: an action that was applied is kept on its row, or it would be applied again", async () => {
    const slow = gate();
    const saved: Array<{ conversation: { relation: { applied?: unknown } } }> = [];
    let applied = 0;
    const row = { id: "C1:1.1", ts: "2026-01-01T00:00:00Z", slackTs: "1.1", triage: null, doneAt: null, snoozedUntil: null, kind: "mention", channel: { id: "C1", name: "c", kind: "channel" }, linked: {}, conversation: null, author: { id: "U2", name: "bo", isBot: false }, text: "x", context: [], matched: [], replies: 0, count: 1 };
    const { inbox: subject } = inbox({
      store: { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: never[]) => void saved.push(...rows), item: async () => row, untriaged: async () => [], addWatch: async () => ({}), prune: async () => ({ items: 0, runs: 0 }) },
      assessor: { assess: async () => ({ classification: { kind: "request", by: "model", records: {} }, relation: { type: "new_candidate", target: null, by: "model" }, triage: { priority: "P2", category: "fyi", summary: "", why: "", draft: null, refs: [], deadline: null, by: "model", triagedAt: "", overridden: false, expectsReply: false }, shortlist: [] }) },
      actions: { apply: async (_: unknown, relation: object) => (applied++, slow.hold(), await slow.wait(), { relation: { ...relation, applied: { what: "added" } } }), undo: async () => {} },
    });
    subject.start();
    await tick(30);
    saved.length = 0;
    (subject as unknown as { triageQueue: Map<string, unknown> }).triageQueue.set(row.id, { floor: null, failures: 0, notBefore: 0 });
    subject.tick();
    await tick();
    expect(applied).toBe(1);
    subject.stop();
    slow.release();
    await tick(30);
    expect(saved.map((r) => r.conversation.relation.applied)).toEqual([{ what: "added" }]);
  });
});

describe("JiraSync", () => {
  function sync(slowAt: "issue" | "transitions") {
    const slow = gate();
    const wrote: string[] = [];
    const state = { enabled: true };
    const task = { id: "t1", state: "implementing", repoPath: "/r", source: null, jira: { key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1", issueType: null, status: "To Do", priority: null, dueAt: null, syncedAt: null, blocked: null } };
    const jira = hotPort({
      issue: async () => (slowAt === "issue" && (await slow.wait()), issue("PLAT-1")),
      transitions: async () => (slowAt === "transitions" && (await slow.wait()), [{ id: "1", name: "x", to: { name: "Doing", categoryKey: null } }]),
      transition: async () => void wrote.push("transition a"),
      comment: async () => void wrote.push("comment a"),
    });
    const sync = jiraSyncOf({
      pipeline: { get: async () => task, events: async () => [], stageRuns: async () => [], artifacts: async () => [], record: async (_: string, kind: string) => void wrote.push(kind), setJira: async () => (wrote.push("setJira"), task), policyFor: async () => ({ jira: { on: { implementing: "Doing" }, comments: "none", fields: {} } }) },
      jira: jira.port,
      get enabled() {
        return state.enabled;
      },
    } as never);
    const event = { taskId: "t1", kind: "transition", payload: { from: "plan", to: "implementing" } } as never;
    return { sync, slow, wrote, state, jira, event };
  }

  it.each(["issue", "transitions"] as const)("turned off while %s is read: the issue is not moved and the link is left as it is", async (at) => {
    const { sync: subject, slow, wrote, state, event } = sync(at);
    slow.hold();
    const reaction = subject.handle(event);
    await tick();
    state.enabled = false;
    slow.release();
    await reaction;
    expect(wrote).toEqual([]);
  });

  it("a reaction that waits its turn behind another is dropped when it was turned off meanwhile", async () => {
    const { sync: subject, slow, wrote, state, event } = sync("issue");
    slow.hold();
    const both = Promise.all([subject.handle(event), subject.handle(event)]);
    await tick();
    state.enabled = false;
    slow.release();
    await both;
    expect(wrote).toEqual([]);
  });

  it("off, still says on the issue what a person tapped, and nothing the machine would say by itself; with no Jira at all, neither", async () => {
    const { sync: subject, wrote, state } = sync("issue");
    const options = (subject as unknown as { options: { pipeline: Record<string, unknown>; configured?: boolean } }).options;
    options.pipeline.get = async () => ({ id: "t1", state: "implementing", repoPath: "/r", source: { kind: "jira", key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1", issueType: null }, jira: { key: "PLAT-1", url: "https://acme.atlassian.net/browse/PLAT-1", issueType: null, status: "To Do", priority: null, dueAt: null, syncedAt: null, blocked: null } });
    options.pipeline.policyFor = async () => ({ jira: { on: {}, comments: "milestones", fields: {} } });
    state.enabled = false;
    const reply = (by: string) => subject.handle({ taskId: "t1", kind: "task.reply", payload: { body: "Done.", by } } as never);
    options.configured = true;
    await reply("machine");
    expect(wrote).toEqual([]);
    await reply("person");
    expect(wrote).toEqual(["comment a"]);
    options.configured = false;
    await reply("person");
    expect(wrote).toEqual(["comment a"]);
  });

  it("writes with the client it read with, though the credential changed in between", async () => {
    const { sync: subject, slow, wrote, jira, event } = sync("transitions");
    slow.hold();
    const reaction = subject.handle(event);
    await tick();
    jira.swap({ issue: async () => issue("PLAT-1"), transitions: async () => [], transition: async () => void wrote.push("transition b"), comment: async () => void wrote.push("comment b") } as never);
    slow.release();
    await reaction;
    expect(wrote).toContain("transition a");
    expect(wrote).not.toContain("transition b");
  });
});

describe("PrWatch", () => {
  it("stopped while a PR is read: no card is moved and no workspace is synced", async () => {
    const slow = gate();
    const sent: string[] = [];
    const watch = new PrWatch({
      github: fakeGitHub({ prMerged: async () => (await slow.wait(), { state: "closed", merged: true }) as never }), intervalMs: 20,
      watching: async () => [{ id: "c1", route: "review", repoPath: null, source: { repo: "o/a", number: 1 }, since: new Date(0) }], sync: async () => void sent.push("sync"), send: async () => void sent.push("send"), onMerged: async () => void sent.push("merged"), policy: async () => ({}), warn: (line: string) => void sent.push(line),
    } as never);
    slow.hold();
    watch.start();
    await tick();
    watch.stop();
    slow.release();
    await watch.settled();
    expect(sent).toEqual([]);
  });
});

describe("GitHubPulls", () => {
  it("stopped while the inbox is read: what it found is neither kept nor told, and the next run asks GitHub as who it is now", async () => {
    const slow = gate();
    const published: string[] = [];
    const build = (login: string) => fakeGitHub({ viewer: async () => ({ login, teams: [] }), searchMyPrs: async () => (login === "old" && (await slow.wait()), [{ repo: "o/a", number: 1, updatedAt: login }]) as never, prFacts: async () => Promise.reject(new Error(`facts of ${login}`)) });
    const hot = hotPort(build("old"));
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github: hot.port, intervalMs: 60_000, allIntervalMs: 60_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => void published.push("inbox"), publishAll: () => {} });
    slow.hold();
    pulls.start();
    await tick();
    pulls.stop();
    // As `DomainLoops.swap` does it.
    pulls.forget();
    hot.swap(build("new"));
    slow.release();
    await pulls.settled();
    expect(published).toEqual([]);
    expect(pulls.snapshot.polledAt).toBeNull();
    pulls.start();
    await tick();
    pulls.stop();
    expect([...(pulls as unknown as { viewers: Map<string, { me: { login: string } }> }).viewers.values()].map(({ me }) => me.login)).toEqual(["new"]);
  });
});

describe("GitHubPulls, the list of all", () => {
  it("stopped while every PR is read: the list is neither kept nor told", async () => {
    const slow = gate();
    const published: string[] = [];
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github: fakeGitHub({ viewer: async () => ({ login: "ada", teams: [] }), searchMyPrs: async () => [], listOpenPrs: async () => (await slow.wait(), { prs: [], capped: [], calls: 1 }) }), intervalMs: 60_000, allIntervalMs: 60_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => {}, publishAll: () => void published.push("all") });
    slow.hold();
    pulls.start();
    await tick();
    pulls.stop();
    slow.release();
    await pulls.settled();
    expect([pulls.all.polledAt, published]).toEqual([null, []]);
  });
});

describe("SlackInbox", () => {
  it("stopped while who you are is asked: nothing is stored, and nothing is pruned", async () => {
    const { inbox: subject, slow, saved } = inbox();
    slow.hold();
    subject.start();
    await tick();
    subject.stop();
    slow.release();
    await subject.settled();
    expect(saved).toEqual([]);
  });

  it("restarted with an event waiting: the next event still asks for a poll soon", async () => {
    const { inbox: subject } = inbox();
    subject.start();
    await tick();
    subject.handleSocketEvent({ type: "message", channel: "C1", ts: "1.1" } as never);
    subject.stop();
    subject.start();
    await tick();
    const armed = subject as unknown as { soon: unknown };
    expect(armed.soon).toBeUndefined();
    subject.handleSocketEvent({ type: "message", channel: "C1", ts: "1.2" } as never);
    expect(armed.soon).toBeDefined();
    subject.stop();
    expect(armed.soon).toBeUndefined();
  });

  it("stopped while channels are listed: what was read until then is not stored either", async () => {
    const slow = gate();
    const kept: string[] = [];
    const message = { ts: "2.0", user: "U2", botId: null, text: "<@U1> hi", subtype: null, threadTs: null, replyCount: 0, latestReply: null };
    const { inbox: subject } = inbox({
      store: { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: unknown[]) => void (rows.length > 0 && kept.push("save")), item: async () => null, untriaged: async () => [], addWatch: async () => ({}), prune: async () => (kept.push("prune"), { items: 0, runs: 0 }) },
      slack: { me: async () => ({ id: "U1", name: "ada" }), searchMentions: async () => ({ hits: [], nextCursor: null }), usergroups: async () => [], conversations: async (types: string[]) => (types.includes("im") ? [{ id: "D1", name: "bo", kind: "dm" }] : (await slow.wait(), [])), history: async () => [message], userInfo: async (id: string) => ({ id, name: id, isBot: false }), channelInfo: async (id: string) => ({ id, name: id, kind: "dm" }), permalink: async () => "", replies: async () => [] },
    });
    slow.hold();
    subject.start();
    await tick(30);
    subject.stop();
    slow.release();
    await subject.settled();
    expect(kept).toEqual([]);
    subject.start();
    await tick(30);
    subject.stop();
    expect(kept).toEqual(["save", "prune"]);
  });

  it("stopped while a triaged row is read again: its answer is not stored", async () => {
    const slow = gate();
    const did: string[] = [];
    let triaged = false;
    const row = { id: "C1:1.1", ts: "2026-01-01T00:00:00Z", slackTs: "1.1", triage: null, doneAt: null, snoozedUntil: null, kind: "mention", channel: { id: "C1", name: "c", kind: "channel" }, linked: {}, conversation: null, author: { id: "U2", name: "bo", isBot: false }, text: "x", context: [], matched: [], replies: 0, count: 1 };
    const { inbox: subject } = inbox({
      store: { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: unknown[]) => void (rows.length > 0 && did.push("save")), item: async () => (triaged && (slow.hold(), await slow.wait()), row), untriaged: async () => [], addWatch: async () => ({}), prune: async () => ({ items: 0, runs: 0 }) },
      triager: { triage: async () => ((triaged = true), new Map()) },
    });
    subject.start();
    await tick(30);
    (subject as unknown as { triageQueue: Map<string, unknown> }).triageQueue.set(row.id, { floor: null, failures: 0, notBefore: 0 });
    subject.tick();
    await tick();
    expect(triaged).toBe(true);
    subject.stop();
    slow.release();
    await tick(30);
    expect(did).toEqual([]);
  });

  it.each([true, false])("a triage run whose loop was stopped (%s) stores nothing, and one that was not stores its answer", async (stopped) => {
    const slow = gate();
    const did: string[] = [];
    let asked = 0;
    const row = { id: "C1:1.1", ts: "2026-01-01T00:00:00Z", slackTs: "1.1", triage: null, doneAt: null, snoozedUntil: null, kind: "mention", channel: { id: "C1", name: "c", kind: "channel" }, linked: {}, conversation: null, author: { id: "U2", name: "bo", isBot: false }, text: "x", context: [], matched: [], replies: 0, count: 1 };
    const { inbox: subject } = inbox({
      store: { items: async () => [], watches: async () => [], latestTs: async () => "1.0", save: async (rows: unknown[]) => void (rows.length > 0 && did.push("save")), item: async () => row, untriaged: async () => [], addWatch: async () => ({}), prune: async () => ({ items: 0, runs: 0 }) },
      triager: { triage: async () => (asked++, await slow.wait(), new Map()) },
    });
    subject.start();
    await tick(30);
    slow.hold();
    const queue = (subject as unknown as { triageQueue: Map<string, unknown> }).triageQueue;
    queue.set(row.id, { floor: null, failures: 0, notBefore: 0 });
    subject.tick();
    await tick();
    expect(asked).toBe(1);
    if (stopped) subject.stop();
    slow.release();
    await tick(30);
    expect(did).toEqual(stopped ? [] : ["save"]);
    // Asked again by the next run.
    if (stopped) expect([...queue.keys()]).toEqual([row.id]);
    subject.stop();
  });
});

describe("a credential swapped while its loops are off", () => {
  it("is another account for what a person refreshes: nothing known of the old one is used, and a pass under way is fenced", async () => {
    const asked: string[] = [];
    const build = (login: string) => fakeGitHub({ viewer: async () => (asked.push(login), { login, teams: [] }), searchMyPrs: async () => [] });
    const hot = hotPort(build("old"));
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github: hot.port, intervalMs: 60_000, allIntervalMs: 60_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => {}, publishAll: () => {} });
    const loops = new DomainLoops({ name: "github", enabled: () => false, loops: [{ name: "pulls", start: () => pulls.start(), stop: () => pulls.stop(), settled: () => pulls.settled(), fence: pulls.fence, forget: () => pulls.forget() }] });
    await pulls.pollOnce();
    const before = pulls.fence.pass();
    await loops.swap(() => hot.swap(build("new")));
    await pulls.pollOnce();
    expect(asked).toEqual(["old", "new"]);
    expect(before.ended).toBe(true);
  });
});

describe("DomainLoops", () => {
  it("does not start a loop whose last pass has not ended, unless it is fenced, and starts it once it has", async () => {
    const slow = gate();
    const log: string[] = [];
    const loops = new DomainLoops({ name: "x", enabled: () => true, settleMs: 10, loops: [{ name: "poll", start: () => void log.push("start"), stop: () => void log.push("stop"), settled: () => slow.wait() }] });
    await loops.reconcile();
    slow.hold();
    await loops.swap(() => void log.push("swap"));
    expect(log).toEqual(["start", "stop", "swap"]);
    slow.release();
    await tick();
    expect(log).toEqual(["start", "stop", "swap", "start"]);
    await loops.close();
  });

  it("turned off, answers only once the pass under way has ended or was fenced", async () => {
    const slow = gate();
    let enabled = true;
    let ended = false;
    const loops = new DomainLoops({ name: "x", enabled: () => enabled, settleMs: 5_000, loops: [{ name: "poll", start: () => {}, stop: () => {}, settled: () => slow.wait().then(() => void (ended = true)) }] });
    await loops.reconcile();
    slow.hold();
    enabled = false;
    let answered = false;
    const off = loops.reconcile().then(() => void (answered = true));
    await tick(30);
    expect(answered).toBe(false);
    slow.release();
    await off;
    expect(ended).toBe(true);
  });

  it("fences a loop at its stop, though the loop does not do so itself, and starts it again without waiting for ever", async () => {
    const fence = new Fence();
    const wrote: string[] = [];
    const loops = new DomainLoops({ name: "x", enabled: () => true, settleMs: 5, loops: [{ name: "poll", fence, start: () => {}, stop: () => {}, settled: () => new Promise(() => {}) }] });
    await loops.reconcile();
    const before = fence.pass().guard({ write: async () => void wrote.push("old") });
    await loops.swap(() => {});
    await before.write().catch(() => {});
    await fence.pass().guard({ write: async () => void wrote.push("new") }).write();
    expect([wrote, loops.names]).toEqual([["new"], ["poll"]]);
    await loops.close();
  });

  it("closing cuts the wait for a pass short", async () => {
    const slow = gate();
    const loops = new DomainLoops({ name: "x", enabled: () => true, settleMs: 60_000, closeMs: 20, loops: [{ name: "poll", start: () => {}, stop: () => {}, settled: () => slow.wait() }] });
    await loops.reconcile();
    slow.hold();
    const swap = loops.swap(() => {}).catch(() => {});
    await tick();
    const at = Date.now();
    await loops.close();
    await swap;
    expect(Date.now() - at).toBeLessThan(1_000);
    slow.release();
  });

  it("toggled off and on many times while a pass hangs, runs one loop", async () => {
    const slow = gate();
    let enabled = true;
    let running = 0;
    let most = 0;
    const loops = new DomainLoops({ name: "x", enabled: () => enabled, settleMs: 5, loops: [{ name: "poll", start: () => void (most = Math.max(most, ++running)), stop: () => {}, settled: () => slow.wait().then(() => void (running = 0)) }] });
    await loops.reconcile();
    slow.hold();
    for (let i = 0; i < 5; i++) {
      enabled = !enabled;
      await loops.reconcile();
    }
    enabled = true;
    slow.release();
    await tick();
    await loops.reconcile();
    expect(most).toBe(1);
    expect(loops.names).toEqual(["poll"]);
    await loops.close();
  });
});
