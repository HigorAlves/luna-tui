// The publication of committed changes: what the database announces reaches the bus in order, once, and
// what a route already published is not said again.
import type { StreamMessage, Task } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import type { StreamChange } from "@hardness/application/tasks";
import type { TaskRow } from "@hardness/domain/tasks";
import { until } from "@hardness/testing/sse";
import { Bus } from "../bus.ts";
import { ChangeFeed } from "../change-feed.ts";

const row = (id: string, seq: number): StreamChange => ({ seq, task: { id } as unknown as TaskRow });

function wire() {
  const bus = new Bus();
  const said: string[] = [];
  bus.subscribe((m: StreamMessage) => said.push(m.type === "task.updated" ? `${m.task.id}@${m.seq}` : m.type === "task.deleted" ? `${m.id} gone@${m.seq}` : "seq" in m && "entity" in m ? `${m.type} ${m.id}@${m.seq}` : m.type));
  const state = { changes: [] as StreamChange[], last: 0, fail: 0, reads: 0, closed: 0, poke: (_: string) => {}, connected: () => {} };
  const feed = new ChangeFeed({
    bus,
    listen: (on) => {
      state.poke = on.payload;
      state.connected = on.connected;
      return { close: async () => void state.closed++ };
    },
    lastSeq: async () => state.last,
    changesSince: async (since) => {
      state.reads++;
      if (state.fail-- > 0) throw new Error("database is down");
      return state.changes.filter((c) => c.seq > since);
    },
    serialize: async (task) => ({ id: task.id }) as Task,
    settleMs: 5,
    retryMs: 5,
  });
  return { bus, said, state, feed };
}
const changed = '{"type":"changed"}';
const settle = () => new Promise((resolve) => setTimeout(resolve, 40));

describe("the change feed", () => {
  it("publishes every change past where it started, in order, and each once", async () => {
    const { said, state, feed } = wire();
    state.last = 4;
    state.changes = [row("old", 3)];
    await feed.start();
    state.changes.push(row("a", 5), { seq: 6, deleted: "b" }, { seq: 7, entity: "label", id: "l1", value: { id: "l1" } }, { seq: 8, entity: "label", id: "l2", value: null });
    state.poke(changed);
    state.poke(changed);
    await settle();
    expect(said).toEqual(["a@5", "b gone@6", "entity.updated l1@7", "entity.deleted l2@8"]);
    state.poke(changed);
    await settle();
    expect(said).toHaveLength(4);
    await feed.stop();
    expect(state.closed).toBe(1);
  });

  it("does not repeat what a route published for that number, and does publish a later one", async () => {
    const { bus, said, state, feed } = wire();
    await feed.start();
    state.changes = [row("a", 1), { seq: 2, deleted: "b" }];
    state.poke(changed);
    bus.publish({ type: "task.updated", task: { id: "a" } as Task, seq: 1 });
    bus.publish({ type: "task.deleted", id: "b", seq: 2 });
    await settle();
    expect(said).toEqual(["a@1", "b gone@2"]);
    state.changes = [row("a", 3)];
    state.poke(changed);
    await settle();
    expect(said.at(-1)).toBe("a@3");
    await feed.stop();
  });

  it("publishes runs as they are announced, drops what it cannot read, and reads what it missed on a new connection", async () => {
    const { said, state, feed } = wire();
    await feed.start();
    state.poke(JSON.stringify({ type: "run.ended", taskId: "t", runId: "r", stage: "triage", status: "passed", outcome: "pass", endedAt: "2026-12-01T00:00:00.000Z" }));
    state.poke("not json");
    state.poke('{"type":"task.deleted","id":"x"}');
    expect(said).toEqual(["run.ended"]);
    state.changes = [row("a", 1)];
    state.connected();
    await settle();
    expect(said).toEqual(["run.ended", "a@1"]);
    await feed.stop();
  });

  it("tries a failed read again, and says nothing once stopped", async () => {
    const { said, state, feed } = wire();
    await feed.start();
    state.changes = [row("a", 1)];
    state.fail = 2;
    state.poke(changed);
    await until(() => said.length === 1, "the retried read");
    state.changes.push(row("b", 2));
    state.poke(changed);
    await feed.stop();
    await settle();
    expect(said).toEqual(["a@1"]);
  });
});
