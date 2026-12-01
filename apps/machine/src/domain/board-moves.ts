// What a drag on the board would do, and what else a ticket can be asked: pure, so the board and the routes say the same thing, and a refusal says why.
// A move is never a way around a gate: it is the gate's own decision, the start, or an end of the session that holds the ticket.
import { COLUMNS, type Column, type ItemAction, RUNNING, RUN_OR_GATE, type SessionStage, TERMINAL, type TaskHold, type TaskRoute, type TaskState, columnOf } from "@hardness/contracts";

/** What the rules read of a ticket. */
export interface BoardFacts {
  state: TaskState;
  route: TaskRoute;
  resumeTo: TaskState | null;
  queued: boolean;
  session: { stage: SessionStage | null } | null;
  /** The open approval. */
  gate: { id?: string; state: TaskState; requested: Record<string, unknown> } | null;
  worktree: boolean;
  branch: boolean;
  /** The ticket was merged into another: an undo is offered. */
  merged: boolean;
  hold?: TaskHold | null;
  /** A Luna Notch work order of before: its Stop ends a gate (RFC 0004). */
  notch?: boolean;
}

export type MoveCommand =
  | { kind: "start" }
  | { kind: "decide"; decision: "approved" | "sent_back"; needsReason: boolean }
  /** A person closes a ticket a session worked. */
  | { kind: "finish" }
  /** A person ends the session's hold. */
  | { kind: "release" }
  /** A person gives the ticket to the pipeline. */
  | { kind: "handoff" };

export interface BoardMove {
  to: Column;
  allowed: boolean;
  reason: string | null;
  confirm: string | null;
  /** It sends the ticket back, so it takes a note (`reason`). */
  needsReason: boolean;
  /** Null when it is not allowed. */
  command: MoveCommand | null;
}

/** The column the first stage of a route is in; a `config` card runs none. */
const ENTRY_COLUMN: Record<TaskRoute, Column | null> = { feature: "Triage", setup: "Intake", config: null, ci_fix: "Verify", review: "Verify", address: "Build" };

interface Legal {
  command: MoveCommand;
  confirm?: string;
}

const approve = (confirm?: string): Legal => ({ command: { kind: "decide", decision: "approved", needsReason: false }, ...(confirm ? { confirm } : {}) });
const sendBack = (): Legal => ({ command: { kind: "decide", decision: "sent_back", needsReason: true } });

const isSplit = (outcome: unknown): boolean => outcome === "split" || outcome === "split_failed";
const isRelease = (f: BoardFacts): boolean => f.route !== "review" && f.gate?.requested.gate === "ship_approval";
/** A stage runs (or waits for a slot to): the running states, and the two that can hold a stage, with no gate open. */
const runs = (f: BoardFacts): boolean => RUNNING.has(f.state) || (f.route === "feature" && RUN_OR_GATE.has(f.state) && f.gate === null);

const MERGES = "This merges the pull request.";

/** The columns a drag may reach from here, each with what it does. */
function legalMoves(f: BoardFacts): Partial<Record<Column, Legal>> {
  const outcome = f.gate?.requested.outcome;
  switch (f.state) {
    case "draft": {
      const entry = ENTRY_COLUMN[f.route];
      return entry && entry !== "Intake" ? { [entry]: { command: { kind: "start" } } } : {};
    }
    case "in_session":
      return {
        Intake: { command: { kind: "release" }, confirm: "This ends the session's hold on the ticket. The session is not stopped." },
        Triage: { command: { kind: "handoff" }, confirm: "This gives the ticket to the pipeline, which starts it. The session is not stopped." },
        Done: { command: { kind: "finish" }, confirm: "This ends the session's hold and closes the ticket." },
      };
    case "awaiting_setup":
      if (!f.gate || f.gate.requested.kind === "context") return {};
      if (f.gate.requested.kind === "dedup") return f.route !== "feature" ? {} : { Triage: approve("This says the ticket is not a duplicate.") };
      if (f.route === "feature") return { Triage: approve("This writes the proposed luna.yaml.") };
      return f.route === "setup" || f.route === "config" ? { Done: approve("This writes the proposed luna.yaml and closes the ticket.") } : {};
    case "awaiting_approval":
      if (!f.gate || f.route !== "feature" || isSplit(outcome)) return {};
      if (outcome === "conversation") return { Triage: sendBack(), Done: approve("This sends the reply and closes the ticket.") };
      if (outcome === "archive") return { Triage: sendBack(), Done: approve("This archives the ticket.") };
      return { Build: approve() };
    case "awaiting_test_check":
      return f.gate && f.route === "feature" ? { Build: approve() } : {};
    case "awaiting_design":
      return f.gate && f.route === "feature" ? { Build: sendBack() } : {};
    case "awaiting_ship":
      if (!f.gate) return {};
      if (f.route === "review") return { Verify: sendBack() };
      if (f.route !== "feature") return {};
      return isRelease(f) ? { Done: approve(MERGES) } : { Evidence: sendBack() };
    case "reviewing_memory":
      return f.gate && f.route === "feature" ? { Done: approve() } : {};
    case "escalated":
      return f.gate && f.route === "feature" ? { Plan: sendBack() } : {};
    default:
      return {};
  }
}

/** Why a drag that is not one of `legalMoves` does nothing. */
function refusal(f: BoardFacts, to: Column): string {
  if (TERMINAL.has(f.state)) return "The ticket has ended.";
  if (f.state === "in_session") return "A session works on this ticket, and says which stage it is in.";
  if (f.queued) return "The ticket waits for a free slot.";
  if (runs(f)) return "A stage is running. Stop it first.";
  switch (f.state) {
    case "draft": {
      const entry = ENTRY_COLUMN[f.route];
      return entry && entry !== "Intake" ? `A ticket starts in ${entry}. Move it there to start it.` : "This ticket has no column to start in.";
    }
    case "paused_rate_limit":
      return "The ticket is paused until the usage window resets.";
    case "pr_watch":
      return "The ticket waits for its pull request to be merged or closed.";
    case "awaiting_answers":
      return "Answer the open questions first.";
    case "awaiting_setup":
      return f.gate?.requested.kind === "context" ? "Give the ticket what it misses first." : "Answer the setup in the ticket first.";
    case "awaiting_approval":
      return isSplit(f.gate?.requested.outcome) ? "Answer the split in the ticket." : "Approve the plan, or send it back in the ticket.";
    case "escalated":
      return "Answer the escalation in the ticket.";
    default:
      return to === "Done" ? "The ticket is done when its pull request is merged." : "Answer the gate in the ticket.";
  }
}

export function moveOf(f: BoardFacts, to: Column): BoardMove {
  const no = (reason: string): BoardMove => ({ to, allowed: false, reason, confirm: null, needsReason: false, command: null });
  if (columnOf(f.state, f.resumeTo, f.session) === to) return no(`The ticket is already in ${to}.`);
  const legal = f.queued ? undefined : legalMoves(f)[to];
  if (!legal) return no(refusal(f, to));
  return { to, allowed: true, reason: null, confirm: legal.confirm ?? null, needsReason: legal.command.kind === "decide" && legal.command.needsReason, command: legal.command };
}

/** Every column, in the board's order. */
export const movesOf = (f: BoardFacts): BoardMove[] => COLUMNS.map((to) => moveOf(f, to));

const BEFORE_BUILD: ReadonlySet<TaskState> = new Set<TaskState>(["draft", "setup", "awaiting_setup", "triage", "awaiting_answers", "test_design", "awaiting_approval", "awaiting_test_check"]);
const HELD = "A session works on this ticket. End the session first.";
const ENDED = "The ticket has ended.";

/** What a decision on the open gate may be; null when there is none to answer that way. */
function approvable(f: BoardFacts): string | null {
  if (!f.gate) return "No gate is open.";
  const no = "This gate is not approved.";
  if (f.state === "escalated") return null;
  if (f.state === "awaiting_setup") return f.gate.requested.kind === "context" ? "Give the ticket what it misses first." : f.route === "feature" || f.route === "setup" || f.route === "config" ? null : no;
  if (f.state === "awaiting_ship") return f.route === "review" || f.route === "feature" ? null : no;
  if (f.route !== "feature") return no;
  if (f.state === "awaiting_approval") return f.gate.requested.outcome === "split_failed" ? "There is no valid split to approve. Send it back, reject it or keep the ticket whole." : null;
  return f.state === "awaiting_test_check" || f.state === "awaiting_design" || f.state === "reviewing_memory" ? null : no;
}

function sendable(f: BoardFacts): string | null {
  if (!f.gate) return "No gate is open.";
  const no = "This gate is not sent back.";
  if (f.state === "awaiting_setup") return f.route === "config" ? no : null;
  if (f.route === "review") return f.state === "awaiting_ship" || (f.state === "escalated" && f.resumeTo === "shipping") ? null : no;
  if (f.route !== "feature") return no;
  if (f.state === "awaiting_ship") return isRelease(f) ? "The release question is approved or rejected." : null;
  return f.state === "awaiting_approval" || f.state === "awaiting_test_check" || f.state === "awaiting_design" || f.state === "escalated" ? null : no;
}

function rejectable(f: BoardFacts): string | null {
  if (!f.gate) return "No gate is open.";
  if (f.state === "awaiting_approval" && f.route === "feature") return f.gate.requested.outcome === undefined || isSplit(f.gate.requested.outcome) ? null : "Only a plan is rejected.";
  if (f.state === "awaiting_ship" && isRelease(f)) return null;
  if (f.state === "awaiting_setup" && f.route === "config") return null;
  return "Only a plan or a release question is rejected.";
}

function approveConfirm(f: BoardFacts): string | null {
  if (f.state === "escalated" && f.gate?.requested.taskCeiling) return "This lets the ticket spend one more ceiling.";
  if (f.state === "awaiting_ship" && isRelease(f)) return MERGES;
  if (f.state === "awaiting_ship" && f.route === "review") return "This posts the review.";
  if (f.state === "awaiting_approval" && f.gate?.requested.outcome === "conversation") return "This sends the reply and closes the ticket.";
  if (f.state === "awaiting_approval" && f.gate?.requested.outcome === "archive") return "This archives the ticket.";
  return null;
}

/** A project's and the day's budget are raised; a ticket's own ceiling is granted at its gate, and a repository's is its luna.yaml's. */
function raisable(f: BoardFacts): string | null {
  switch (f.hold?.scope) {
    case undefined:
      return "No budget holds the ticket.";
    case "ticket":
      return "Approve the ticket's gate to grant one more ceiling, or set its ceiling.";
    case "repo":
      return "The repository's budget is in its luna.yaml.";
    default:
      return null;
  }
}

/** What a ticket can be asked now. `start` to `raise`: the pipeline; the rest: the ticket itself and its session. */
export function actionsOf(f: BoardFacts): ItemAction[] {
  const held = f.state === "in_session";
  const ended = TERMINAL.has(f.state);
  const item = (id: string, reason: string | null, confirm: string | null = null): ItemAction => ({ id, allowed: reason === null, reason, confirm: reason === null ? confirm : null });
  const piped = (why: string | null): string | null => (held ? HELD : ended ? ENDED : why);
  const auto = f.state === "escalated" ? (f.gate?.requested.auto as { held?: boolean } | null | undefined) : null;
  const stopsAtGate = f.notch === true && f.state.startsWith("awaiting_");
  return [
    item("start", piped(f.state !== "draft" ? "The ticket has started." : f.route === "config" ? "This ticket has no stage to start." : null)),
    item("approve", piped(approvable(f)), approveConfirm(f)),
    item("request_changes", piped(sendable(f))),
    item("reject", piped(rejectable(f)), "This archives the ticket."),
    item("answer", piped(f.state === "awaiting_answers" ? null : "The ticket has no open questions.")),
    item("hold", piped(!auto ? "The machine does not answer this gate by itself." : auto.held === true ? "The gate is on hold." : null)),
    item("release", piped(!auto ? "The machine does not answer this gate by itself." : auto.held === true ? null : "The gate is not on hold.")),
    item("abort", piped(runs(f) || stopsAtGate || (f.state === "paused_rate_limit" && f.resumeTo !== null) ? null : "No stage is running."), "This stops the stage that runs."),
    item("resume", piped(f.state === "paused_rate_limit" && f.resumeTo !== null ? null : "The ticket is not paused.")),
    item("rewatch", piped(f.state === "pr_watch" ? null : "The ticket does not watch a pull request.")),
    item("raise", piped(raisable(f))),
    item("merge", piped(!BEFORE_BUILD.has(f.state) || f.worktree || f.branch ? "The ticket has reached Build." : null), "This closes the ticket as a duplicate."),
    item("unmerge", f.merged ? null : "The ticket was not merged into another."),
    item("archive", piped(null), "This ends the ticket."),
    item("delete", held ? HELD : runs(f) ? "A stage is running. Stop it first." : null, "This deletes the ticket and its history."),
    item("remove_worktree", held ? HELD : !f.worktree ? "The ticket has no worktree." : runs(f) ? "A stage is running. Stop it first." : null, "This removes the ticket's folder."),
    item("take_session", piped(f.state === "draft" && f.route === "feature" && !f.queued ? null : "Only a ticket that has not started can be worked by a session.")),
    item("end_session", held ? null : "No session works on this ticket.", "This ends the session's hold on the ticket. The session is not stopped."),
    item("handoff", held ? null : "No session works on this ticket.", "This gives the ticket to the pipeline, which starts it."),
  ];
}
