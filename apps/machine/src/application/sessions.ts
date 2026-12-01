// A session on someone's Mac that works a ticket and reports here (RFC 0015). One session holds a ticket at a time, and every change is made under the
// ticket's row lock, so two sessions never both think they hold it. Nothing here runs a stage, opens a gate or expires by a clock; whether the session's
// pull request was merged is read from GitHub, never taken from its word.
import { type HandoffInput, type ReleaseSessionInput, type SessionReportInput, type TakeSessionInput, type TaskSession, columnOf } from "@hardness/contracts";

import { LocalSessionError, TransitionError } from "../domain/transition.ts";
import type { TaskRow } from "../domain/task.ts";
import type { Pipeline } from "./pipeline.ts";
import { Refusal } from "./refusal.ts";

type Events = Array<{ kind: string; payload: Record<string, unknown> }>;

const mismatch = (): Refusal => new Refusal(409, "session_mismatch", "this session does not hold the ticket");

/** The ticket's holder, when it is this session. */
function held(task: TaskRow, by: { sessionId: string } | { force: true }): TaskSession {
  const session = task.state === "in_session" ? task.session : null;
  if (!session || ("sessionId" in by && session.sessionId !== by.sessionId)) throw mismatch();
  return session;
}

/** The card no longer starts by itself: a ticket a session had starts by a click. Cleared as it is taken and as it is released, from the locked row: a writer
 *  that read the card before the take may have put the flag back. */
function unstarted(task: TaskRow): Partial<TaskRow> {
  if (!task.card?.startWhenReady) return {};
  const { startWhenReady: _noLonger, ...card } = task.card;
  return { card };
}

const FREE = { execution: "pipeline", session: null } as const;

export class Sessions {
  constructor(
    private readonly pipeline: Pick<Pipeline, "get" | "sessionEvent" | "sessionReport" | "requireCheckout" | "startHandedOff">,
    private readonly now: () => Date = () => new Date(),
  ) {}

  /** A session takes a draft. The same session again changes nothing. */
  async take(id: string, input: TakeSessionInput): Promise<{ task: TaskRow; taken: boolean }> {
    const check = (task: TaskRow): boolean => {
      if (task.state !== "in_session") return true;
      if (task.session?.sessionId === input.sessionId) return false;
      throw new Refusal(409, "session_held", "another session holds this ticket");
    };
    const before = await this.pipeline.get(id);
    if (!check(before)) return { task: before, taken: false };
    const session: TaskSession = { ...input, stage: null, status: "working", summary: null, pr: null, checks: null, costUsd: null, takenAt: this.now().toISOString(), reportedAt: null };
    try {
      const task = await this.pipeline.sessionEvent(
        id,
        { type: "session_taken" },
        async (now) => {
          // A draft that a stage is about to run, or that another session just handed to the pipeline, is not free.
          if (now.queued || now.handoff?.pending) throw new TransitionError(now, { type: "session_taken" });
          return { execution: "session", session, handoff: null, ...unstarted(now) };
        },
        [{ kind: "session.taken", payload: { sessionId: input.sessionId, agent: input.agent, client: input.client } }],
      );
      return { task, taken: true };
    } catch (error) {
      // It was taken between the read and the lock: by this session's own retry, or by another.
      if (error instanceof TransitionError) {
        const after = await this.pipeline.get(id);
        if (!check(after)) return { task: after, taken: false };
      }
      throw error;
    }
  }

  /** What the session says it is doing. A report whose key was seen changes nothing. */
  async report(id: string, input: SessionReportInput): Promise<TaskRow> {
    const { sessionId, reportKey, pr, ...said } = input;
    return this.pipeline.sessionReport(id, async (task, tx) => {
      const session = held(task, { sessionId });
      if (!(await tx.noteSessionReport(id, sessionId, reportKey))) return null;
      const given = Object.fromEntries(Object.entries(said).filter(([, value]) => value !== undefined));
      const same = pr && session.pr && session.pr.repo.toLowerCase() === pr.repo.toLowerCase() && session.pr.number === pr.number;
      // The state of the pull request is what the backend read of it; a new one is open until it has.
      const nextPr = pr === undefined ? session.pr : pr === null ? null : { repo: pr.repo, number: pr.number, state: same ? session.pr!.state : ("open" as const) };
      const next: TaskSession = { ...session, ...given, pr: nextPr, reportedAt: this.now().toISOString() };
      const [from, to] = [columnOf("in_session", null, session), columnOf("in_session", null, next)];
      const events: Events = [
        { kind: "session.reported", payload: { sessionId, ...(next.stage ? { stage: next.stage } : {}), status: next.status, ...(from !== to ? { from, to } : {}) } },
        ...(pr && !same ? [{ kind: "session.pr_opened", payload: { repo: pr.repo, number: pr.number } }] : []),
      ];
      return { patch: { session: next }, events };
    });
  }

  /** The session lets go, or a person's click ends its hold: the ticket is a draft again. */
  release(id: string, by: ReleaseSessionInput): Promise<TaskRow> {
    return this.end(id, { type: "session_released" }, by, FREE, "session.released");
  }

  /** The ticket goes to the pipeline, which starts it where a start enters. The release, the note and the promise to start are one transaction. */
  async handoff(id: string, input: HandoffInput): Promise<TaskRow> {
    const { branch, note, ...by } = input;
    held(await this.pipeline.get(id), by as ReleaseSessionInput);
    // Nothing to start in is said before the session loses its ticket.
    await this.pipeline.requireCheckout(id);
    await this.end(id, { type: "session_released" }, by as ReleaseSessionInput, { ...FREE, handoff: { branch: branch ?? null, note: note ?? null, at: this.now().toISOString(), pending: true } }, "session.handed_off");
    return this.pipeline.startHandedOff(id);
  }

  /** A person moved the ticket to Done. */
  finish(id: string, by: ReleaseSessionInput): Promise<TaskRow> {
    return this.end(id, { type: "session_finished" }, by, {}, "session.finished");
  }

  /** The backend read the session's pull request: a merged one closes the ticket, any other state is noted. Nothing changes when the session has another by now. */
  async prRead(id: string, seen: { repo: string; number: number; state: "open" | "merged" | "closed" }): Promise<void> {
    const same = (task: TaskRow): TaskSession | null => {
      const session = task.state === "in_session" ? (task.session ?? null) : null;
      return session?.pr && session.pr.repo === seen.repo && session.pr.number === seen.number ? session : null;
    };
    if (seen.state === "merged") {
      await this.pipeline
        .sessionEvent(
          id,
          { type: "session_merged" },
          async (task) => {
            const session = same(task);
            if (!session) throw mismatch();
            return { session: { ...session, pr: { ...session.pr!, state: "merged" } } };
          },
          [{ kind: "session.pr_merged", payload: { repo: seen.repo, number: seen.number } }],
        )
        .catch((error: unknown) => {
          // It ended, or reported another pull request, since the read.
          if (!(error instanceof Refusal) && !(error instanceof TransitionError)) throw error;
        });
      return;
    }
    await this.pipeline.sessionReport(id, async (task) => {
      const session = same(task);
      if (!session || session.pr!.state === seen.state) return null;
      return { patch: { session: { ...session, pr: { ...session.pr!, state: seen.state } } }, events: [{ kind: seen.state === "closed" ? "session.pr_closed" : "session.pr_reopened", payload: { repo: seen.repo, number: seen.number } }] };
    });
  }

  private end(id: string, event: { type: "session_released" } | { type: "session_finished" }, by: ReleaseSessionInput, patch: Partial<TaskRow>, kind: string): Promise<TaskRow> {
    return this.pipeline
      .sessionEvent(
        id,
        event,
        async (task) => {
          held(task, by);
          return { ...patch, ...unstarted(task) };
        },
        [{ kind, payload: { by: "force" in by ? "person" : "session" } }],
      )
      .catch((error: unknown) => {
        // Not held at all: the state refuses the event before the holder is looked at.
        if (error instanceof TransitionError && !(error instanceof LocalSessionError)) throw mismatch();
        throw error;
      });
  }
}
