// One stream's feed over fakes: where it starts over, what it keeps, and the order it sends in.
import type { StreamMessage, Task } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import type { StreamChange } from "@hardness/application/tasks";
import type { TaskRow } from "@hardness/domain/tasks";
import { type FeedFilter, ReplayFeed } from "../replay.ts";

const row = (id: string, seq: number) => ({ seq, task: { id, source: null } as unknown as TaskRow });
const label = (id: string, seq: number, value: Record<string, unknown> | null = { id }) => ({ seq, entity: "label" as const, id, value });

function wire(changes: StreamChange[], position: { last: number; pruned: number }, filter: Partial<FeedFilter> = {}) {
  const sent: StreamMessage[] = [];
  const log = { changes, position, reads: 0 };
  const feed = new ReplayFeed(
    {
      changesSince: async (since) => {
        log.reads++;
        return log.changes.filter((c) => c.seq > since).sort((a, b) => a.seq - b.seq);
      },
      position: async () => log.position,
      serialize: async (task) => ({ id: task.id }) as Task,
      sourceOf: async () => null,
      write: async (message) => void sent.push(message),
    },
    { since: null, source: null, names: null, areas: null, ...filter },
  );
  const said = () => sent.map((m) => (m.type === "task.updated" ? `task ${m.task.id}` : m.type === "entity.updated" ? `${m.entity} ${m.id}` : m.type === "entity.deleted" ? `${m.entity} ${m.id} gone` : m.type === "reset" ? `reset ${m.reason} ${m.seq}` : m.type));
  return { feed, sent, said, log };
}

describe("the replay", () => {
  it("sends tasks and entities in the order of their numbers, an entity's value or its deletion", async () => {
    const { feed, sent, said } = wire([label("l1", 2, { name: "bug" }), row("a", 3), label("l2", 5, null), row("b", 4)], { last: 5, pruned: 0 }, { since: 1 });
    await feed.read();
    expect(said()).toEqual(["label l1", "task a", "task b", "label l2 gone"]);
    expect(sent[0]).toEqual({ type: "entity.updated", entity: "label", id: "l1", seq: 2, value: { name: "bug" } });
    expect(sent[3]).toEqual({ type: "entity.deleted", entity: "label", id: "l2", seq: 5 });
  });

  it("reads again on an entity poked past its cursor, and not on one it already sent", async () => {
    const { feed, said, log } = wire([row("a", 1)], { last: 1, pruned: 0 }, { since: 0 });
    await feed.read();
    log.changes = [...log.changes, label("l1", 2)];
    feed.offer({ type: "entity.updated", entity: "label", id: "l1", seq: 2, value: { stale: true } });
    await feed.read();
    const reads = log.reads;
    feed.offer({ type: "entity.updated", entity: "label", id: "l1", seq: 2, value: {} });
    expect(log.reads).toBe(reads);
    expect(said()).toEqual(["task a", "label l1"]);
  });
});

describe("reset", () => {
  it("replaces the replay of a cursor older than what was pruned, and goes on from its seq", async () => {
    const { feed, said, log } = wire([row("a", 8), row("b", 12)], { last: 12, pruned: 10 }, { since: 5 });
    await feed.read();
    expect(said()).toEqual(["reset pruned 12"]);
    log.changes = [...log.changes, row("c", 13)];
    feed.offer({ type: "task.updated", task: { id: "c" } as Task, seq: 13 });
    await feed.read();
    expect(said()).toEqual(["reset pruned 12", "task c"]);
  });

  it("replaces the replay of a cursor ahead of the sequence: another database", async () => {
    const { feed, said } = wire([row("a", 1)], { last: 1, pruned: 0 }, { since: 900 });
    await feed.read();
    expect(said()).toEqual(["reset ahead 1"]);
  });

  it("is not sent at the pruned number itself, at the last one, or twice in a row", async () => {
    for (const since of [10, 12]) {
      const { feed, said } = wire([row("a", 12)], { last: 12, pruned: 10 }, { since });
      await feed.read();
      expect(said()).toEqual(since === 10 ? ["task a"] : []);
    }
  });

  it("is sent when the prune lands between the reads: what was read is dropped, never half a replay", async () => {
    const { feed, said, log } = wire([row("a", 8)], { last: 8, pruned: 0 }, { since: 5 });
    const read = feed.read();
    log.position = { last: 9, pruned: 7 };
    await read;
    expect(said()).toEqual(["reset pruned 9"]);
  });

  it("is never sent to a stream with no cursor, nor to a live one a later prune passes", async () => {
    const live = wire([], { last: 5, pruned: 5 });
    await live.feed.read();
    expect(live.said()).toEqual([]);
    const old = wire([row("a", 6)], { last: 6, pruned: 0 }, { since: 5 });
    await old.feed.read();
    old.log.position = { last: 40, pruned: 30 };
    old.log.changes = [row("a", 40)];
    feedTask(old.feed, "a", 40);
    await old.feed.read();
    expect(old.said()).toEqual(["task a", "task a"]);
  });
});
const feedTask = (feed: ReplayFeed, id: string, seq: number) => feed.offer({ type: "task.updated", task: { id } as Task, seq });

describe("areas", () => {
  it("keeps the areas asked for, in the replay and live, and always a reset", async () => {
    const { feed, said } = wire([row("a", 1), label("l1", 2)], { last: 2, pruned: 0 }, { since: 0, areas: new Set(["planner", "jira"]) });
    await feed.read();
    feed.offer({ type: "jira.changed", site: "https://acme.atlassian.net" });
    feed.offer({ type: "inbox.changed" });
    feed.offer({ type: "run.ended", taskId: "a", runId: "r", stage: "triage", status: "passed", outcome: "pass", endedAt: "t" });
    feedTask(feed, "a", 9);
    expect(said()).toEqual(["label l1", "jira.changed"]);
    const gone = wire([], { last: 2, pruned: 2 }, { since: 1, areas: new Set(["jira"]) });
    await gone.feed.read();
    expect(gone.said()).toEqual(["reset pruned 2"]);
  });

  it("with a source, run messages of another source's task are left out", async () => {
    const { feed, said } = wire([], { last: 0, pruned: 0 }, { since: 0, source: "notch" });
    feed.offer({ type: "run.ended", taskId: "t", runId: "r", stage: "triage", status: "passed", outcome: "pass", endedAt: "t" });
    feed.offer({ type: "floor.changed" });
    await new Promise((resolve) => setTimeout(resolve, 5));
    expect(said()).toEqual(["floor.changed"]);
  });
});
