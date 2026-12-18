// A loop that is stopped, disabled or given another credential while a pass is under way: the pass writes nothing more, the next run does its work once,
// and what the loop remembers (issues it answered, issues it declined) is still known. Every fake hangs where a real call would be slow.
import { describe, expect, it } from "vitest";

import { hotPort } from "@application/ops/hot-port.ts";
import { JiraSites, oneSite } from "../jira-sites.ts";
import { JiraIntake } from "../jira-intake.ts";
import { JiraSync } from "../jira-sync.ts";
import { JiraWatch } from "../jira-watch.ts";

const tick = (ms = 15) => new Promise((resolve) => setTimeout(resolve, ms));
/** Waits for what a test expects, and fails the test when it does not happen in time. */
const until = async (what: () => boolean) => {
  for (let i = 0; i < 1500 && !what(); i++) await new Promise((resolve) => setTimeout(resolve, 2));
  if (!what()) throw new Error("it never happened");
};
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
const jiraSyncWith = (given: Given) => {
  const on = Object.getOwnPropertyDescriptor(given, "enabled");
  const options = { ...given, enabled: () => Boolean(on?.get ? on.get.call(given) : on?.value) };
  const credential = { id: "c", site: "acme.atlassian.net", email: "", token: "t", cloudId: null, tokenExpiresAt: null };
  options.sites = new JiraSites({ credentials: { list: () => (options.configured === false ? [] : [credential]) }, connect: () => given.jira });
  return { sync: new JiraSync(options), options };
};
const jiraSyncOf = (given: Given) => jiraSyncWith(given).sync;

/** A call that hangs while held, and can be let go. */
function gate() {
  let open!: () => void;
  let held = Promise.resolve();
  return { hold: () => void (held = new Promise((resolve) => (open = resolve))), release: () => open(), wait: () => held };
}
const issue = (key: string) => ({ key, url: `https://acme.atlassian.net/browse/${key}`, summary: key, description: "", status: "To Do", statusCategory: "new", issueType: "Task", priority: null, dueAt: null, labels: [], updated: "2026-01-01T00:00:00Z", reporter: null, assignee: null, components: [], comments: [] });

function jiraIntake(verdict: "ready" | "not_for_agent" = "ready", repos: () => Promise<string[]> = async () => ["/r"]) {
  const slow = gate();
  const made: string[] = [];
  const comments: string[] = [];
  let triaged = 0;
  const jira = { search: async () => ({ issues: [issue("PLAT-1")], nextPageToken: null }), comment: async (key: string) => void comments.push(key), me: async () => ({ accountId: "me" }) };
  const pipeline: Record<string, (...args: never[]) => Promise<unknown>> = {
    findByJiraKey: async (key: string) => (made.includes(key) ? { id: "t" } : null),
    createTask: async (input: { source: { key: string } }) => (made.push(input.source.key), { id: "task0000" }),
    record: async () => {},
  } as never;
  const intake = jiraIntakeOf({
    pipeline,
    jira, policies: { for: async () => ({ jira: { intake: { jql: "x", everySecs: 0 }, comments: "milestones" }, decisions: {} }) },
    triager: { triage: async () => (triaged++, await slow.wait(), { verdict, reason: "r" }) }, repos, tickMs: 20, log: () => {},
  } as never);
  return { intake, slow, made, comments, pipeline, triaged: () => triaged };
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
    await until(() => made.length === 1 && comments.length === 1);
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
    await until(() => made.length === 1);
    intake.stop();
    expect([made, comments]).toEqual([["PLAT-1"], ["PLAT-1"]]);
  });

  it.each(["createTask", "record"] as const)("stopped during %s: the card is there, and the issue hears nothing from a loop that is off", async (at) => {
    const { intake, slow, made, comments, pipeline } = jiraIntake();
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
    const count = (jql: string) => searched.filter((one) => one === jql).length;
    intake.start();
    await until(() => count("/fast") > 1);
    expect(count("/slow")).toBe(1);
    slow.release();
    await until(() => count("/slow") > 1);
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
    const asked: string[] = [];
    const { intake, triaged } = jiraIntake("not_for_agent", async () => (asked.push("x"), ["/r"]));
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
    const { intake, slow, comments, pipeline } = jiraIntake();
    const recorded: string[] = [];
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
    const { sync, options } = jiraSyncWith({
      pipeline: { get: async () => task, events: async () => [], stageRuns: async () => [], artifacts: async () => [], record: async (_: string, kind: string) => void wrote.push(kind), setJira: async () => (wrote.push("setJira"), task), policyFor: async () => ({ jira: { on: { implementing: "Doing" }, comments: "none", fields: {} } }) },
      jira: jira.port,
      get enabled() {
        return state.enabled;
      },
    } as never);
    const event = { taskId: "t1", kind: "transition", payload: { from: "plan", to: "implementing" } } as never;
    return { sync, options, slow, wrote, state, jira, event };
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
    const { sync: subject, options, wrote, state } = sync("issue");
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
