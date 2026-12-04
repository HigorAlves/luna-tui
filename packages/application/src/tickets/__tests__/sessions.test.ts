// A ticket's session against the transition table, over a row in memory; Postgres and the whole pipeline are in packages/adapters/src/http/routes/tasks/__tests__/board.test.ts.
import type { TaskState } from "@hardness/contracts";
import { beforeEach, describe, expect, it } from "vitest";

import type { TaskRow } from "@hardness/domain/tasks";
import { LocalSessionError, NO_RETRIES, TransitionError, transition } from "@hardness/domain/tasks";
import { Refusal } from "../refusal.ts";
import { SessionPrs } from "../session-prs.ts";
import { Sessions } from "../sessions.ts";
import type { TaskTx } from "@application/tasks/task-store.ts";

const A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const take = (sessionId = A) => ({ sessionId, agent: "claude-code" as const, client: "luna-notch" });

let row: TaskRow;
let events: string[];
let started: number;
let noCheckout: boolean;
let sessions: Sessions;
let others: TaskRow[];

beforeEach(() => {
  row = { id: "t1", state: "draft", route: "feature", retries: { ...NO_RETRIES }, resumeTo: null, queued: false, session: null, handoff: null, execution: "pipeline", card: { startWhenReady: true, dependsOn: ["x"] } } as unknown as TaskRow;
  events = [];
  started = 0;
  noCheckout = false;
  others = [];
  const keys = new Set<string>();
  const tx = {
    noteSessionReport: async (_t: string, session: string, key: string) => !keys.has(`${session}/${key}`) && !!keys.add(`${session}/${key}`),
    sessionPrHolder: async (pr: { repo: string; number: number }, except: string) => others.find((t) => t.id !== except && t.state === "in_session" && t.session?.pr?.repo.toLowerCase() === pr.repo.toLowerCase() && t.session.pr.number === pr.number)?.id ?? null,
  } as unknown as TaskTx;
  sessions = new Sessions(
    {
      get: async () => row,
      sessionEvent: async (_id, event, within, record = []) => {
        const step = transition(row, event);
        const patch = await within(row, tx);
        row = { ...row, state: step.state, ...patch };
        events.push(...record.map((r) => r.kind));
        return row;
      },
      sessionReport: async (_id, within) => {
        const change = await within(row, tx);
        if (change) {
          row = { ...row, ...change.patch };
          events.push(...change.events.map((e) => e.kind));
        }
        return row;
      },
      requireCheckout: async () => {
        if (noCheckout) throw new Refusal(409, "no_checkout", "none");
        return null;
      },
      startHandedOff: async () => {
        started++;
        row = { ...row, state: "triage", handoff: { ...row.handoff!, pending: false } };
        return row;
      },
    },
    () => new Date("2026-12-01T12:00:00Z"),
    { facts: async () => ({ state: "open", head: "luna/14", headRepo: "acme/app" }), repoOf: async () => "github.com/acme/app", held: async () => others },
  );
});

const set = (state: TaskState, over: Partial<TaskRow> = {}) => (row = { ...row, state, ...over });

describe("take", () => {
  it("makes a draft the session's, and a machine that would have started it no longer will", async () => {
    const { task, taken } = await sessions.take("t1", take());
    expect(taken).toBe(true);
    expect(task).toMatchObject({ state: "in_session", execution: "session", session: { sessionId: A, agent: "claude-code", client: "luna-notch", stage: null, status: "working", pr: null, costUsd: null, takenAt: "2026-12-01T12:00:00.000Z" } });
    expect(task.card?.startWhenReady).toBeUndefined();
    expect(JSON.stringify(task.session)).not.toContain("/Users");
  });

  it("is answered again to the same session and refused to another", async () => {
    await sessions.take("t1", take());
    expect(await sessions.take("t1", take())).toMatchObject({ taken: false });
    await expect(sessions.take("t1", take(B))).rejects.toMatchObject({ status: 409, code: "session_held" });
    expect(events).toEqual(["session.taken"]);
  });

  it("is refused from any other state, from a queued draft and from one on its way to the pipeline", async () => {
    for (const state of ["triage", "awaiting_approval", "escalated", "closed", "archived", "pr_watch"] as const) {
      set(state);
      await expect(sessions.take("t1", take()), state).rejects.toThrow(TransitionError);
    }
    set("draft", { queued: true });
    await expect(sessions.take("t1", take())).rejects.toThrow(TransitionError);
    set("draft", { queued: false, handoff: { branch: null, note: null, at: "x", pending: true } });
    await expect(sessions.take("t1", take())).rejects.toThrow(TransitionError);
  });
});

describe("report", () => {
  beforeEach(async () => void (await sessions.take("t1", take())));

  it("moves nothing but what it says, and a key seen before changes nothing", async () => {
    await sessions.report("t1", { sessionId: A, reportKey: "1", stage: "Verify", summary: "half", costUsd: 1.2 });
    expect(row).toMatchObject({ state: "in_session", session: { stage: "Verify", summary: "half", costUsd: 1.2, status: "working" } });
    await sessions.report("t1", { sessionId: A, reportKey: "1", stage: "Ship" });
    expect(row.session!.stage).toBe("Verify");
  });

  it("says done without closing anything", async () => {
    await sessions.report("t1", { sessionId: A, reportKey: "1", status: "done" });
    expect(row.state).toBe("in_session");
  });

  it("names a pull request; its state is never the session's word", async () => {
    await sessions.report("t1", { sessionId: A, reportKey: "1", branch: "luna/14", pr: { repo: "github.com/acme/app", number: 12, state: "merged" } });
    expect(row).toMatchObject({ state: "in_session", session: { pr: { number: 12, state: "open" } } });
    await sessions.prRead("t1", { repo: "github.com/acme/app", number: 12, state: "closed" });
    await sessions.report("t1", { sessionId: A, reportKey: "2", branch: "luna/14", pr: { repo: "github.com/Acme/app", number: 12 } });
    expect(row.session!.pr!.state).toBe("closed");
    await sessions.report("t1", { sessionId: A, reportKey: "3", branch: "luna/14", pr: { repo: "github.com/acme/app", number: 13 } });
    expect(row.session!.pr!.state).toBe("open");
    expect(events.filter((e) => e === "session.pr_opened")).toHaveLength(2);
  });

  it("refuses a pull request another ticket's session holds, whatever the case of its name", async () => {
    others = [{ id: "t2", state: "in_session", session: { sessionId: B, pr: { repo: "github.com/Acme/app", number: 12, state: "open" } } } as unknown as TaskRow, { id: "t3", state: "closed", session: { pr: { repo: "github.com/acme/app", number: 13, state: "merged" } } } as unknown as TaskRow];
    await expect(sessions.report("t1", { sessionId: A, reportKey: "1", branch: "luna/14", pr: { repo: "github.com/acme/app", number: 12 } })).rejects.toMatchObject({ code: "pr_mismatch", message: expect.stringMatching(/another ticket/) });
    await sessions.report("t1", { sessionId: A, reportKey: "2", branch: "luna/14", pr: { repo: "github.com/acme/app", number: 13 } });
    expect(row.session!.pr!.number).toBe(13);
  });

  it("is refused to another session, and after the session ended", async () => {
    await expect(sessions.report("t1", { sessionId: B, reportKey: "1" })).rejects.toMatchObject({ code: "session_mismatch" });
    await sessions.release("t1", { sessionId: A });
    await expect(sessions.report("t1", { sessionId: A, reportKey: "2" })).rejects.toMatchObject({ code: "session_mismatch" });
  });
});

describe("the ends", () => {
  beforeEach(async () => void (await sessions.take("t1", take())));

  it("release gives the draft back, by its holder or a person", async () => {
    await expect(sessions.release("t1", { sessionId: B })).rejects.toMatchObject({ code: "session_mismatch" });
    await sessions.release("t1", { sessionId: A });
    expect(row).toMatchObject({ state: "draft", execution: "pipeline", session: null });
    await expect(sessions.release("t1", { sessionId: A })).rejects.toMatchObject({ code: "session_mismatch" });
    await sessions.take("t1", take(B));
    await sessions.release("t1", { force: true });
    expect(row.state).toBe("draft");
  });

  it("a takeover is a force release, then a take", async () => {
    await sessions.release("t1", { force: true });
    expect((await sessions.take("t1", take(B))).task.session!.sessionId).toBe(B);
    await expect(sessions.report("t1", { sessionId: A, reportKey: "late" })).rejects.toMatchObject({ code: "session_mismatch" });
  });

  it("a hand-off leaves what it says for the first stage and starts the ticket", async () => {
    await expect(sessions.handoff("t1", { sessionId: B })).rejects.toMatchObject({ code: "session_mismatch" });
    expect(started).toBe(0);
    await sessions.handoff("t1", { sessionId: A, branch: "luna/14", note: "half done" });
    expect(started).toBe(1);
    expect(row).toMatchObject({ state: "triage", execution: "pipeline", session: null, handoff: { branch: "luna/14", note: "half done", pending: false } });
  });

  it("a hand-off that cannot start leaves the session its ticket", async () => {
    noCheckout = true;
    await expect(sessions.handoff("t1", { sessionId: A })).rejects.toMatchObject({ code: "no_checkout" });
    expect(row).toMatchObject({ state: "in_session", session: { sessionId: A } });
  });

  it("finish closes and keeps what the session said", async () => {
    await sessions.finish("t1", { force: true });
    expect(row).toMatchObject({ state: "closed", session: { sessionId: A } });
  });

  it("a merge the backend saw closes it; one of another pull request does not", async () => {
    await sessions.report("t1", { sessionId: A, reportKey: "1", branch: "luna/14", pr: { repo: "github.com/acme/app", number: 12 } });
    await sessions.prRead("t1", { repo: "github.com/acme/app", number: 11, state: "merged" });
    expect(row.state).toBe("in_session");
    await sessions.prRead("t1", { repo: "github.com/acme/app", number: 12, state: "merged" });
    expect(row).toMatchObject({ state: "closed", session: { pr: { state: "merged" } } });
    await expect(sessions.prRead("t1", { repo: "github.com/acme/app", number: 12, state: "merged" })).resolves.toBeUndefined();
  });

  it("what would reach it behind the session is refused as the session's", () => {
    expect(() => transition(row, { type: "start" })).toThrow(LocalSessionError);
  });
});

describe("reading the pull requests", () => {
  it("reads each held ticket's own, and one that cannot be read stops no other", async () => {
    const pr = (number: number, state = "open") => ({ id: `t${number}`, session: { pr: { repo: "github.com/acme/app", number, state } } }) as unknown as TaskRow;
    const read: number[] = [];
    const said: Array<[string, string]> = [];
    const warned: string[] = [];
    const prs = new SessionPrs({
      held: async () => [pr(1), pr(2), pr(3), pr(4, "merged"), { id: "none", session: { pr: null } } as unknown as TaskRow],
      reader: { state: async (_repo, number) => (read.push(number), number === 1 ? Promise.reject(new Error("502")) : number === 2 ? "open" : "merged") },
      sessions: { prRead: async (id, seen) => void said.push([id, seen.state]) },
      intervalMs: 1000,
      warn: (m) => void warned.push(m),
    });
    await prs.tick();
    expect(read).toEqual([1, 2, 3]);
    expect(said).toEqual([["t3", "merged"]]);
    expect(warned).toEqual(["session pull request github.com/acme/app#1: 502"]);
  });
});
