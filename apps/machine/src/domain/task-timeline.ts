// A task's timeline: the journey through the stages, how the wall-clock time was spent, and every event in the words the task page shows.
// Assembled from rows the machine already keeps (all of its events, approvals, stage runs, comments); nothing here is stored and no pipeline decision reads it.
import { COLUMNS, COLUMN_OF, type Column, type Comment, type EntryKind, RUNNING, RUN_OR_GATE, type TaskState, type TimelineActor, type TimelineBy, type TimelineEntry, type TimelineStageView, WAITING_ON_USER, isTerminal } from "@hardness/contracts";

import type { ApprovalRow, EventRow, StageRunRow, TaskRow } from "./task.ts";
import { commentsAround, planGateOf, planStepsOf, planVersionOf } from "./task-view.ts";

export interface TimelineInput {
  task: Pick<TaskRow, "state" | "createdAt" | "stateSince" | "updatedAt" | "source" | "jira">;
  /** Every event of the task, oldest first. */
  events: readonly EventRow[];
  approvals: readonly ApprovalRow[];
  runs: readonly StageRunRow[];
  comments: readonly Comment[];
  now: Date;
  /** The ticket's estimate and its labels' names, for the line that says what triage wrote (as they are now). */
  plan: { estimateMinutes: number | null; labels: readonly string[] };
  /** How long the stage the task is in may run (its SLA), when one applies. */
  limitMs: number | null;
  /** The place of the card in the line for a slot (1 is next, in the order the tickets joined it) while it waits for one; null when it does not. */
  queuePosition: number | null;
}

/** The timeline before it is cut to a view and a page: every stage with every entry, in order. */
export interface Journey {
  since: string;
  totals: { agentsMs: number; onYouMs: number; waitingForStartMs: number; notTriagedMs: number; wallMs: number };
  stages: Array<Omit<TimelineStageView, "entries"> & { entries: Array<TimelineEntry & { key: Key }> }>;
  next: { stage: Column; when: string } | null;
  movesBack: number;
}

/** Where an entry sorts: its time, then the event it follows, then its id. */
export type Key = readonly [number, number, string];

const STAGE_VERB: Partial<Record<TaskState, string>> = {
  setup: "sets the repository up",
  triage: "triages the ticket",
  test_design: "writes the plan and the tests",
  implementing: "builds the change",
  verifying: "reviews the change",
  e2e: "runs the browser check",
  delivering: "opens the pull request",
  ci_watch: "watches the checks",
  evidence: "makes the evidence",
  shipping: "ships the pull request",
  reviewing: "reviews the pull request",
  addressing: "answers the review",
  reviewing_memory: "learns from the card",
};

const GATE_NOUN: Partial<Record<TaskState, string>> = {
  awaiting_approval: "the plan",
  awaiting_test_check: "the tests",
  awaiting_design: "the design",
  awaiting_ship: "the release",
  awaiting_setup: "the setup",
  awaiting_answers: "the answers",
  escalated: "the escalation",
  reviewing_memory: "what it learned",
};

const NEXT_WHEN_GATE: Partial<Record<TaskState, string>> = {
  awaiting_setup: "when you give the context",
  awaiting_answers: "when you answer",
  awaiting_approval: "when you approve the plan",
  awaiting_test_check: "when you approve the tests",
  awaiting_design: "when you sign off the design",
  awaiting_ship: "when you approve the release",
  reviewing_memory: "when you review what it learned",
  escalated: "when you decide",
};

const NEXT_WHEN: Record<Column, string> = {
  Intake: "when the card is started",
  Triage: "when triage finishes",
  Plan: "when the plan is approved",
  Build: "when the pull request is found",
  Verify: "when the checks pass",
  Evidence: "when the evidence is ready",
  Ship: "when the pull request is merged",
  Done: "",
};

const ENGINE_NAME: Record<string, string> = { claude: "Claude Code", codex: "Codex", openai: "OpenAI", jev: "Jev" };
/** The agent an engine id names: `claude:opus` is Claude Code. */
const agentOf = (engine: string): TimelineActor => ({ kind: "agent", name: ENGINE_NAME[engine.split(":")[0]!] ?? engine, engine });
/** The agent a run was on, or the machine for a run that was none (a script stage names no engine). */
const ranBy = (engine: string | null | undefined): TimelineActor => (engine ? agentOf(engine) : SYSTEM);
const PERSON: TimelineActor = { kind: "person", name: "you" };
const SYSTEM: TimelineActor = { kind: "system", name: "Luna" };

const object = (value: unknown): Record<string, unknown> | null => (value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : null);
const str = (value: unknown): string | undefined => (typeof value === "string" && value.trim() !== "" ? value : undefined);
/** A line of someone's words: one line, cut. */
const line = (value: unknown, max = 200): string | undefined => {
  const text = str(value)?.replace(/\s+/g, " ").trim();
  return text === undefined ? undefined : text.length > max ? `${text.slice(0, max - 1)}…` : text;
};
const humanize = (kind: string): string => {
  const words = kind.replace(/[._]/g, " ");
  return words.charAt(0).toUpperCase() + words.slice(1);
};

/** `1h 20m`, `45m`, `30s`. */
export function duration(ms: number): string {
  const secs = Math.max(0, Math.round(ms / 1000));
  if (secs < 60) return `${secs}s`;
  const mins = Math.floor(secs / 60);
  if (mins < 60) return `${mins}m`;
  const hours = Math.floor(mins / 60);
  if (hours < 24) return mins % 60 === 0 ? `${hours}h` : `${hours}h ${mins % 60}m`;
  const days = Math.floor(hours / 24);
  return hours % 24 === 0 ? `${days}d` : `${days}d ${hours % 24}h`;
}

interface Change {
  at: Date;
  state: TaskState;
  /** The `transition` event that made it; null for the card's start and a repaired tail. */
  event: EventRow | null;
}

const WAITING_MIN_MS = 60_000;

const isState = (value: unknown): value is TaskState => typeof value === "string" && Object.hasOwn(COLUMN_OF, value);
const isHeld = (state: TaskState): boolean => state === "escalated" || state === "paused_rate_limit" || state === "in_session";
const byTime = (a: EventRow, b: EventRow): number => a.at.getTime() - b.at.getTime() || Number(a.id) - Number(b.id);

/** Whether a transition sends the plan back: the card goes round again, and stays in the stage it was in. */
const isPlanSendBack = (payload: Record<string, unknown>): boolean => payload.event === "sent_back" && (payload.from === "awaiting_approval" || payload.from === "awaiting_test_check");

export function journeyOf(input: TimelineInput): Journey {
  const { task, now } = input;
  const created = task.createdAt.getTime();
  // Oldest first, ties by id; a transition that names no state the board knows is an entry and no move.
  const events = [...input.events].sort(byTime).filter((e, i, all) => i === 0 || e.id !== all[i - 1]!.id);
  const transitions = events.filter((e) => e.kind === "transition" && isState(e.payload.to));

  // The states the card was in, from its creation: the transitions say each move, none before the card was made or before the one that went on it; a state the row holds that they do not end in is a move the log missed.
  const firstFrom = transitions[0]?.payload.from;
  const changes: Change[] = [{ at: task.createdAt, state: isState(firstFrom) ? firstFrom : transitions.length === 0 ? task.state : "draft", event: null }];
  for (const e of transitions) changes.push({ at: new Date(Math.max(e.at.getTime(), changes.at(-1)!.at.getTime())), state: e.payload.to as TaskState, event: e });
  if (changes.at(-1)!.state !== task.state) changes.push({ at: new Date(Math.max((task.stateSince ?? task.updatedAt).getTime(), changes.at(-1)!.at.getTime())), state: task.state, event: null });
  const terminal = isTerminal(task.state);
  const endAt = terminal ? changes.at(-1)!.at.getTime() : Math.max(now.getTime(), changes.at(-1)!.at.getTime());

  // Time, ms by ms, in exactly one of four ways. What the card spent over (archived, then restored) is not its time.
  const totals = { agentsMs: 0, onYouMs: 0, waitingForStartMs: 0, notTriagedMs: 0, wallMs: 0 };
  const pieces: Array<{ from: number; to: number; kind: "agents" | "onYou" | "waitingForStart" | "notTriaged"; change: number }> = [];
  const starts = events.filter((e) => e.kind === "stage.started");
  const windows = (kind: TaskState) => input.approvals.filter((a) => a.kind === kind).map((a) => [a.createdAt.getTime(), (a.decidedAt ?? now).getTime()] as const);
  const queueGaps: Array<{ at: number; ms: number; change: number; open: boolean }> = [];
  for (const [i, change] of changes.entries()) {
    const from = change.at.getTime();
    const open = i === changes.length - 1;
    const to = open ? endAt : changes[i + 1]!.at.getTime();
    if (to <= from || isTerminal(change.state)) continue;
    const put = (a: number, b: number, kind: (typeof pieces)[number]["kind"]) => {
      if (b > a) pieces.push({ from: a, to: b, kind, change: i });
    };
    const state = change.state;
    if (state === "draft") put(from, to, "notTriaged");
    else if (RUN_OR_GATE.has(state)) {
      // A state that holds a stage or a gate waits on you only while its approval is open.
      let cursor = from;
      for (const [a, b] of windows(state).map(([x, y]) => [Math.max(x, from), Math.min(y, to)] as const).filter(([x, y]) => y > x).sort((p, q) => p[0] - q[0])) {
        put(cursor, Math.max(cursor, a), "agents");
        put(Math.max(cursor, a), Math.max(cursor, b), "onYou");
        cursor = Math.max(cursor, b);
      }
      put(cursor, to, "agents");
    } else if (WAITING_ON_USER.has(state)) put(from, to, "onYou");
    else if (RUNNING.has(state)) {
      // From entering the state to its stage's container starting, the card waited for a slot or for a start: while it is in the state with no run yet, it waits still.
      const began = starts.find((e) => e.at.getTime() >= from && e.at.getTime() < to && e.payload.stage === state);
      const ready = began ? began.at.getTime() : open ? to : from;
      put(from, ready, "waitingForStart");
      put(ready, to, "agents");
      if (ready - from >= WAITING_MIN_MS) queueGaps.push({ at: from, ms: ready - from, change: i, open: !began && open });
    } else if (state === "paused_rate_limit") put(from, to, "waitingForStart");
    else put(from, to, "agents");
  }
  for (const p of pieces) {
    totals[`${p.kind}Ms` as "agentsMs" | "onYouMs" | "waitingForStartMs" | "notTriagedMs"] += p.to - p.from;
    totals.wallMs += p.to - p.from;
  }

  // The stages: runs of the same column. A state that keeps the stage it was in (an escalation, a pause, a session) does not start another, and a plan sent back
  // goes round inside the stage it was sent back from until the card gets past it; only a real move back (Verify to Build) shows a stage again.
  const columns: Column[] = [];
  let anchor: Column | null = null;
  for (const [i, change] of changes.entries()) {
    let column = isHeld(change.state) && i > 0 ? columns[i - 1]! : COLUMN_OF[change.state];
    if (change.event && isPlanSendBack(change.event.payload) && i > 0) anchor = columns[i - 1]!;
    if (anchor !== null) {
      if (COLUMNS.indexOf(column) <= COLUMNS.indexOf(anchor)) column = anchor;
      else anchor = null;
    }
    columns.push(column);
  }
  const segments: Array<{ column: Column; first: number; last: number; start: number; end: number; gap: boolean }> = [];
  let afterGap = false;
  for (const [i, change] of changes.entries()) {
    // Over, and then taken up again: the stretch is no stage, and the stage after it starts again.
    if (isTerminal(change.state) && i < changes.length - 1) {
      afterGap = true;
      continue;
    }
    const last = segments.at(-1);
    if (last && last.column === columns[i] && !afterGap) last.last = i;
    else segments.push({ column: columns[i]!, first: i, last: i, start: change.at.getTime(), end: endAt, gap: afterGap });
    afterGap = false;
  }
  for (const segment of segments) segment.end = segment.last + 1 < changes.length ? changes[segment.last + 1]!.at.getTime() : endAt;

  let movesBack = 0;
  for (const [i, segment] of segments.entries()) if (i > 0 && !segment.gap && COLUMNS.indexOf(segment.column) < COLUMNS.indexOf(segments[i - 1]!.column)) movesBack += 1;

  const entries = entriesOf(input, events);
  for (const gap of queueGaps) {
    const event = changes[gap.change]!.event;
    entries.push({
      id: `q:${event?.id ?? "start"}`,
      at: new Date(gap.at).toISOString(),
      actor: SYSTEM,
      kind: "waiting_for_start",
      text: `${gap.open ? "Waiting" : "Waited"} for a free slot · ${duration(gap.ms)}${gap.open ? " so far" : ""}`,
      tone: "waiting",
      waitMs: gap.ms,
      queuePosition: gap.open ? input.queuePosition : null,
      key: [gap.at, event ? Number(event.id) + 0.5 : 0, `q:${event?.id ?? "start"}`],
    });
  }
  entries.sort(compare);

  // Each entry is in the stage that began last before it (the first stage, for one before them all): in one stage, never two.
  const stageOf = (at: number): number => Math.max(0, segments.findLastIndex((segment) => segment.start <= at));
  const lastSegment = segments.length - 1;
  const stages = segments.map((segment, i) => {
    const current = i === lastSegment && !terminal;
    return {
      stage: segment.column,
      start: new Date(segment.start).toISOString(),
      end: current ? null : new Date(segment.end).toISOString(),
      durationMs: segment.end - segment.start,
      current,
      limitMs: current ? input.limitMs : null,
      by: byOf(input, changes[segment.first]!, i === 0),
      summary: summaryOf(input, {
        column: segment.column,
        current,
        events: events.filter((e) => stageOf(e.at.getTime()) === i),
        approvals: input.approvals.filter((a) => stageOf(a.createdAt.getTime()) === i),
        left: segment.last + 1 < changes.length ? changes[segment.last + 1]!.event : null,
        start: segment.start,
        end: current ? Number.POSITIVE_INFINITY : segment.end,
        all: events,
        waits: queueGaps.filter((gap) => gap.change >= segment.first && gap.change <= segment.last),
      }),
      waitingOnYouMs: pieces.filter((p) => p.kind === "onYou" && p.change >= segment.first && p.change <= segment.last).reduce((sum, p) => sum + (p.to - p.from), 0),
      entries: entries.filter((entry) => stageOf(entry.key[0]) === i),
    };
  });

  const here = segments.at(-1)!.column;
  const upcoming = COLUMNS[COLUMNS.indexOf(here) + 1];
  const next = terminal || here === "Done" || upcoming === undefined ? null : { stage: upcoming, when: NEXT_WHEN_GATE[task.state] ?? NEXT_WHEN[here] };
  return { since: task.createdAt.toISOString(), totals, stages, next, movesBack };
}

const compare = (a: { key: Key }, b: { key: Key }): number => a.key[0] - b.key[0] || a.key[1] - b.key[1] || (a.key[2] < b.key[2] ? -1 : a.key[2] > b.key[2] ? 1 : 0);

/** Who moved the card into a stage, and the phrase the page draws for it. */
function byOf(input: TimelineInput, change: Change, opening: boolean): TimelineBy {
  if (opening) {
    const actor = createdBy(input.task.source);
    return { ...actor, how: `created by ${actor.name}` };
  }
  const payload = change.event?.payload ?? {};
  const actor = payload.event === "stage_done" ? ranBy(lastRunBefore(input.runs, payload.from as TaskState, change.at)?.engine) : actorOfTransition(input, change.event);
  return { ...actor, how: howOf(input, change.event, actor) };
}

/** What the person presses, as the page names it, by the transition's event. */
const YOUR: Record<string, string> = { start: "Start", approved: "Approve", replied: "Approve", sent_back: "Send back", answered: "answer", context_given: "context", stop: "Stop", abort: "Abort" };

/** A person's archive, by its reason. */
const ARCHIVE_VERB: Record<string, string> = { cancelled: "Cancel", rejected: "Reject", split: "Split" };

/** "your Approve, plan v2", "your Start", else "moved by <who>": a card first started from Intake was only moved. */
function howOf(input: TimelineInput, event: EventRow | null, actor: TimelineActor): string {
  const p = event?.payload ?? {};
  if (p.event === "archive") return actor.kind === "person" ? `your ${ARCHIVE_VERB[String(p.archiveReason)] ?? "Archive"}` : `archived by ${actor.name}`;
  const verb = YOUR[String(p.event)];
  if (verb === undefined || actor.kind === "agent" || (p.event === "start" && p.from === "draft")) return `moved by ${actor.name}`;
  const gate = p.event === "approved" || p.event === "sent_back" ? approvalNear(input.approvals, p.from as TaskState, event!.at, "decidedAt") : undefined;
  const version = gate ? planVersionOf(input.approvals, gate) : null;
  return `${actor.kind === "person" ? "your" : `${actor.name}'s`} ${verb}${version === null ? "" : `, plan v${version}`}`;
}

function createdBy(source: TimelineInput["task"]["source"]): TimelineActor {
  switch (source?.kind) {
    case "luna":
      return source.by === "session" ? { kind: "agent", name: "A session" } : PERSON;
    case "notch":
      return PERSON;
    case "github":
    case "github_pr":
    case "github_alert":
      return { kind: "system", name: "GitHub" };
    case "jira":
      return { kind: "system", name: "Jira" };
    case "slack":
      return { kind: "system", name: "Slack" };
    default:
      return SYSTEM;
  }
}

/** Where the card came from, as the page says it. */
const capturedFrom = (source: TimelineInput["task"]["source"]): string => ({ luna: "Luna", notch: "the notch", github: "a GitHub issue", github_pr: "a GitHub pull request", github_alert: "a GitHub alert", jira: "Jira", slack: "Slack", incident: "an incident" }[source?.kind ?? "luna"] ?? "the API");

const lastRunBefore = (runs: readonly StageRunRow[], stage: TaskState, at: Date): StageRunRow | undefined =>
  runs.filter((r) => r.stage === stage && r.startedAt.getTime() <= at.getTime()).sort((a, b) => a.startedAt.getTime() - b.startedAt.getTime()).at(-1);

/** The approval a gate's opening or decision belongs to: the nearest one to the event in time. */
function approvalNear(approvals: readonly ApprovalRow[], kind: TaskState, at: Date, by: "createdAt" | "decidedAt"): ApprovalRow | undefined {
  const near = approvals.filter((a) => a.kind === kind && a[by] !== null).map((a) => ({ a, gap: Math.abs(a[by]!.getTime() - at.getTime()) })).filter((x) => x.gap <= 60_000).sort((x, y) => x.gap - y.gap);
  return near[0]?.a;
}

function actorOfTransition(input: TimelineInput, event: EventRow | null): TimelineActor {
  const p = event?.payload ?? {};
  switch (p.event) {
    case "start":
    case "context_given":
    case "answered":
    case "replied":
    case "sent_back":
    case "approved":
    case "stop":
    case "abort": {
      const gate = approvalNear(input.approvals, p.from as TaskState, event!.at, "decidedAt");
      return gate?.response?.by === "machine" || gate?.response?.auto === true ? SYSTEM : PERSON;
    }
    case "archive": {
      // Decided at a gate (a rejection, a split): whoever decided it. Else a draft a person moved to Done (`cancelled`, only `POST /move` makes it) and a
      // rejection are the person's; the clock's and the PR watch's archives decide no gate and are the machine's.
      const gate = approvalNear(input.approvals, p.from as TaskState, event!.at, "decidedAt");
      if (gate) return gate.response?.by === "machine" || gate.response?.auto === true ? SYSTEM : PERSON;
      return p.archiveReason === "rejected" || p.archiveReason === "cancelled" ? PERSON : SYSTEM;
    }
    case "stage_done":
      return ranBy(lastRunBefore(input.runs, p.from as TaskState, event!.at)?.engine);
    default:
      return SYSTEM;
  }
}

/** One entry for every event, in the words of the page; the comments and the gates' waits besides. */
function entriesOf(input: TimelineInput, events: readonly EventRow[]): Array<TimelineEntry & { key: Key }> {
  const out: Array<TimelineEntry & { key: Key }> = [];
  const { task, runs, approvals } = input;
  const runIndex = new Map([...runs].sort((a, b) => a.startedAt.getTime() - b.startedAt.getTime()).map((run, i) => [run.id, i + 1]));
  const runOf = (event: EventRow): StageRunRow | undefined => (event.stageRunId ? runs.find((r) => r.id === event.stageRunId) : undefined);
  const add = (event: EventRow, entry: Omit<TimelineEntry, "id" | "at" | "tone"> & { tone?: TimelineEntry["tone"] }) =>
    out.push({ id: `e${event.id}`, at: event.at.toISOString(), tone: "normal", ...entry, key: [event.at.getTime(), Number(event.id), `e${event.id}`] });

  let wroteTriage = false;
  for (const event of events) {
    const p = event.payload;
    const stage = str(p.stage) as TaskState | undefined;
    const run = runOf(event);
    const n = run ? runIndex.get(run.id) : undefined;
    switch (event.kind) {
      case "task.created": {
        const title = line(p.title);
        add(event, { actor: createdBy(task.source), kind: "captured", text: `Captured from ${capturedFrom(task.source)}${title ? `: ${title}` : ""}` });
        break;
      }
      case "jira.linked":
        add(event, { actor: SYSTEM, kind: "linked_jira", text: `Linked to Jira ${str(p.key) ?? task.jira?.key ?? "an issue"}${task.jira?.status ? ` · ${task.jira.status}` : ""}` });
        break;
      case "jira.transitioned":
        add(event, { actor: SYSTEM, kind: "jira_moved", text: `Moved ${task.jira?.key ?? "the issue"} to ${str(p.to) ?? "another status"} in Jira` });
        break;
      case "jira.moved":
        add(event, { actor: { kind: "system", name: "Jira" }, kind: "jira_moved", text: `${str(p.key) ?? task.jira?.key ?? "The issue"} reached ${str(p.status) ?? "another status"} in Jira` });
        break;
      case "stage.started": {
        const engine = run?.engine ?? null;
        const doing = stage ? STAGE_VERB[stage] : undefined;
        add(event, { actor: ranBy(engine), kind: "run_started", text: `Started run ${n ?? line(p.attempt) ?? 1}${doing ? ` · ${engine ? agentOf(engine).name : "Luna"} ${doing}` : ""}${run?.modelId ? ` · ${run.modelId}` : ""}${run?.effort ? ` · ${run.effort.charAt(0).toUpperCase()}${run.effort.slice(1)}` : ""}` });
        break;
      }
      case "stage.finished": {
        const status = str(p.status);
        const detail = object(p.detail);
        const actor = ranBy(run?.engine);
        const count = (key: string) => (Array.isArray(detail?.[key]) ? (detail[key] as unknown[]).length : null);
        if (status === "passed" && stage === "triage") {
          const criteria = count("criteria");
          // What the ticket carries now of an estimate and labels is said once, with the first triage that wrote criteria.
          const { estimateMinutes, labels } = wroteTriage ? { estimateMinutes: null, labels: [] as readonly string[] } : input.plan;
          wroteTriage = true;
          const extras = [estimateMinutes ? `an estimate of ${duration(estimateMinutes * 60_000)}` : null, labels.length ? `label${labels.length === 1 ? "" : "s"} ${labels.length === 1 ? labels[0] : `${labels.slice(0, -1).join(", ")} and ${labels.at(-1)}`}` : null].filter((x): x is string => x !== null);
          add(event, { actor, kind: "wrote_plan", text: criteria === null ? "Finished triage" : `Wrote ${criteria} acceptance ${criteria === 1 ? "criterion" : "criteria"}${extras.map((x) => `, ${x}`).join("")}` });
        } else if (status === "passed" && stage === "test_design" && line(detail?.changed)) {
          add(event, { actor, kind: "plan_revised", text: `Revised the plan: ${line(detail?.changed)}` });
        } else if (status === "passed" && stage === "test_design") {
          const steps = count("slices");
          const cases = count("cases");
          add(event, { actor, kind: "wrote_plan", text: steps === null ? "Wrote the plan" : `Wrote the plan: ${steps} ${steps === 1 ? "step" : "steps"}${cases === null ? "" : ` and ${cases} test ${cases === 1 ? "scenario" : "scenarios"}`}` });
        } else {
          const error = line(p.error ?? detail?.error);
          const outcome = str(p.outcome);
          const what = status === "passed" ? "passed" : status === "failed" ? "failed" : status === "paused" ? "paused for the usage limit" : status === "aborted" ? "was stopped" : "ended";
          add(event, { actor, kind: "run_finished", text: `Run ${n ?? line(p.attempt) ?? 1} ${what}${outcome && outcome !== "pass" && status === "passed" ? ` (${outcome})` : ""}`, ...(error && status !== "passed" ? { quote: error } : {}) });
        }
        break;
      }
      case "stage.pr.opened":
        add(event, { actor: SYSTEM, kind: "pr_opened", text: `Opened pull request${typeof p.number === "number" ? ` #${p.number}` : ""}` });
        break;
      case "session.pr_opened":
        add(event, { actor: { kind: "agent", name: "A session" }, kind: "pr_opened", text: `A session opened pull request${typeof p.number === "number" ? ` #${p.number}` : ""}` });
        break;
      case "ci.status":
        add(event, p.state === "red"
          ? { actor: SYSTEM, kind: "checks_failed", text: `${typeof p.failed === "number" ? p.failed : "Some"}${typeof p.total === "number" ? ` of ${p.total}` : ""} checks failed` }
          : { actor: SYSTEM, kind: "checks_passed", text: `${typeof p.total === "number" ? `All ${p.total} checks` : "The checks"} passed` });
        break;
      case "ship.merged":
      case "task.shipped":
      case "session.pr_merged":
        add(event, { actor: SYSTEM, kind: "merged", text: `Pull request${typeof p.number === "number" ? ` #${p.number}` : ""} merged` });
        break;
      case "plan.edited": {
        const fields = Array.isArray(p.fields) ? p.fields.filter((f): f is string => typeof f === "string") : [];
        add(event, { actor: PERSON, kind: "plan_revised", text: `Revised the plan${fields.length ? `: ${fields.join(", ")}` : ""}` });
        break;
      }
      case "record.suggestion_accepted": {
        const fields = Array.isArray(p.fields) ? p.fields.filter((f): f is string => typeof f === "string") : [];
        const named = fields.map((f) => (f === "estimateMinutes" ? "hours" : f));
        add(event, { actor: PERSON, kind: "suggestion", text: `Accepted the suggested ${named.join(" and ") || "values"}` });
        break;
      }
      case "record.suggestion_dismissed":
        add(event, { actor: PERSON, kind: "suggestion", text: "Dismissed the suggestion" });
        break;
      case "plan.auto_approved":
        add(event, { actor: SYSTEM, kind: "approved", text: "Approved the plan on its own: low risk and every check proceeded" });
        break;
      case "stage.slice.committed":
        add(event, { actor: ranBy(run?.engine), kind: "phase", text: `Committed ${line(p.title) ?? line(p.id) ?? "a slice"}` });
        break;
      case "stage.slice.red":
        add(event, { actor: ranBy(run?.engine), kind: "phase", text: `Tests for ${line(p.title) ?? line(p.id) ?? "a slice"} fail as expected` });
        break;
      case "stage.slice.green":
        add(event, { actor: ranBy(run?.engine), kind: "phase", text: `${line(p.title) ?? line(p.id) ?? "A slice"} passes` });
        break;
      case "slot.waited":
      case "stage.held":
      case "budget.held":
        add(event, { actor: SYSTEM, kind: "queued", text: `Held: ${line(p.reason) ?? humanize(event.kind)}`, tone: "waiting", queuePosition: null });
        break;
      case "usage.latched":
        add(event, { actor: SYSTEM, kind: "stopped", text: "Paused until the usage limit resets", tone: "waiting" });
        break;
      case "task.parked":
        add(event, { actor: SYSTEM, kind: "stopped", text: `Parked: ${line(p.reason) ?? "the machine was shutting down"}` });
        break;
      case "stage.restarted":
      case "stage.reattached":
        add(event, { actor: SYSTEM, kind: "resumed", text: stage ? `Picked ${stage} up again after a restart` : "Picked the run up again after a restart" });
        break;
      case "session.taken":
        add(event, { actor: { kind: "agent", name: ENGINE_NAME[str(p.agent) ?? ""] ?? line(p.agent) ?? "A session" }, kind: "session_taken", text: `A session took the ticket${str(p.client) ? ` · ${line(p.client, 60)}` : ""}` });
        break;
      case "session.reported":
        add(event, { actor: { kind: "agent", name: "A session" }, kind: "session_reported", text: `The session reported: ${line(p.status) ?? "an update"}${str(p.stage) ? ` · ${line(p.stage, 40)}` : ""}` });
        break;
      case "task.questions":
        add(event, { actor: SYSTEM, kind: "comment", text: "Posted the questions on the ticket" });
        break;
      case "task.reply":
        add(event, { actor: p.by === "person" ? PERSON : SYSTEM, kind: "comment", text: "Replied on the ticket" });
        break;
      case "transition":
        add(event, transitionEntry(input, event));
        break;
      default:
        add(event, { actor: SYSTEM, kind: "other", text: humanize(event.kind) });
    }
  }

  // Each gate's wait on you: a band after the event that opened it.
  for (const gate of approvals) {
    const opened = input.events.find((e) => e.kind === "transition" && e.payload.to === gate.kind && Math.abs(e.at.getTime() - gate.createdAt.getTime()) <= 60_000);
    const ms = (gate.decidedAt ?? input.now).getTime() - gate.createdAt.getTime();
    if (ms < 1000) continue;
    out.push({
      id: `w:${gate.id}`,
      at: gate.createdAt.toISOString(),
      actor: SYSTEM,
      kind: "waiting_on_you",
      text: `Waiting on you · ${duration(ms)}${gate.decidedAt ? "" : " so far"}`,
      tone: "waiting",
      waitMs: ms,
      key: [gate.createdAt.getTime(), opened ? Number(opened.id) + 0.5 : 0, `w:${gate.id}`],
    });
  }

  for (const comment of input.comments) {
    const quote = line(comment.body, 300);
    out.push({
      id: `c:${comment.id}`,
      at: comment.at,
      actor: comment.author === "person" ? PERSON : comment.author === "session" ? { kind: "agent", name: comment.name ?? "A session" } : SYSTEM,
      kind: "comment",
      text: comment.author === "person" ? "Commented" : `${comment.name ?? (comment.author === "session" ? "A session" : "Luna")} commented`,
      ...(quote ? { quote } : {}),
      tone: "normal",
      key: [Date.parse(comment.at), 0, `c:${comment.id}`],
    });
  }
  return out;
}

type Made = Omit<TimelineEntry, "id" | "at" | "tone"> & { tone?: TimelineEntry["tone"] };

/** What a transition says in the page's words. */
function transitionEntry(input: TimelineInput, event: EventRow): Made {
  const p = event.payload;
  // A transition that names no state the board knows moves nothing: it is told as it is.
  if (!isState(p.to)) return { actor: SYSTEM, kind: "other", text: "Moved" };
  const from = (isState(p.from) ? p.from : p.to) as TaskState;
  const to = p.to;
  const actor = actorOfTransition(input, event);
  const reason = line(p.reason);
  const noun = GATE_NOUN[from] ?? "it";
  const opened = (kind: EntryKind, text: string, quote?: string): Made => ({ actor, kind, text, ...(quote ? { quote } : {}) });
  const decided = approvalNear(input.approvals, from, event.at, "decidedAt");

  switch (p.event) {
    case "approved":
      return from === "escalated" ? opened("resumed", "Sent it on after the escalation", line(decided?.reason)) : opened("approved", `Approved ${noun}`, line(decided?.reason));
    case "sent_back":
      return { ...opened("sent_back", `Sent ${noun} back`, line(decided?.reason) ?? reason), tone: "back" };
    case "answered": {
      const answers = object(decided?.response?.answers);
      const given = answers ? Object.values(answers).find((a) => typeof a === "string") : undefined;
      return opened("answered", given ? `Answered: "${line(given, 120)}"` : "Answered", line(given, 300));
    }
    case "context_given":
      return opened("answered", "Gave the context it asked for");
    case "replied":
      return opened("approved", "Approved the reply");
    case "needs_context":
      return opened("question_asked", "Needs more context before it can start");
    case "archive":
      return p.archiveReason === "rejected" ? opened("cancelled", "Rejected the plan", reason) : opened("archived", `Archived${str(p.archiveReason) ? `: ${line(p.archiveReason, 60)!.replace(/_/g, " ")}` : ""}`, reason);
    case "abort":
      return opened("cancelled", "Cancelled the run");
    case "stop":
      return opened("stopped", "Stopped from the notch");
    case "rate_limited":
      return { ...opened("stopped", "Paused until the usage limit resets"), tone: "waiting" };
    case "window_reset":
      return opened("resumed", "Resumed after the usage limit");
    case "over_budget":
      return { ...opened("stopped", `Held for money${reason ? `: ${reason}` : ""}`), tone: "waiting" };
    case "crash":
      return opened("escalated", "The machine hit an error and escalated", line(p.reason));
    case "merged":
      return opened("archived", "Merged into another card");
    case "pr_watch":
      return p.what === "merged" ? opened("merged", "The pull request was merged") : p.what === "closed" ? opened("archived", "The pull request was closed") : opened("resumed", "Picked the card up again after the pull request changed");
    case "session_taken":
      return opened("session_taken", "A session took the ticket");
    case "session_released":
      return opened("session_reported", "The session let go of the ticket");
    case "session_finished":
      return opened("session_reported", "Moved to Done");
    case "session_merged":
      return opened("merged", "The session's pull request was merged");
    default:
  }

  // A stage ends, or the card starts, and lands in a gate or in the next stage.
  if (to === "awaiting_answers") {
    const gate = approvalNear(input.approvals, to, event.at, "createdAt");
    const questions = Array.isArray(gate?.requested.questions) ? (gate!.requested.questions as unknown[]).map((q) => line(object(q)?.question)).filter((q): q is string => q !== undefined) : [];
    return opened("question_asked", questions.length > 1 ? `Asked ${questions.length} questions` : questions[0] ? `Asked: "${questions[0]}"` : "Asked a question", questions[0]);
  }
  if (to === "awaiting_approval") {
    const outcome = str(approvalNear(input.approvals, to, event.at, "createdAt")?.requested.outcome);
    return opened("plan_ready", outcome === "conversation" ? "Reply ready for your approval" : outcome === "archive" ? "Archive proposed for your approval" : "Plan ready for your approval");
  }
  if (to === "awaiting_test_check") return opened("plan_ready", "Tests ready for your check");
  if (to === "awaiting_design") return opened("other", "Waiting for your design sign-off");
  if (to === "awaiting_ship") return opened("other", "Waiting for your release approval");
  if (to === "awaiting_setup") return opened("other", "Waiting for your setup");
  if (to === "reviewing_memory") return opened("other", "What it learned is ready for you");
  if (to === "escalated") return opened("escalated", `Escalated${reason ? `: ${reason}` : ""}`, reason);
  if (to === "archived") return opened("archived", "Archived", reason);
  if (to === "closed") return opened("merged", "Merged and closed");
  return opened("phase", p.event === "start" ? "Started" : COLUMN_OF[to] !== COLUMN_OF[from] ? `Moved to ${COLUMN_OF[to]}` : `Now at ${to.replace(/_/g, " ")}`);
}

const plural = (n: number, one: string, many: string): string => `${n} ${n === 1 ? one : many}`;
/** 1st, 2nd, 3rd, 4th, 11th, 21st, 112th. */
export function ordinal(n: number): string {
  const teen = n % 100 >= 11 && n % 100 <= 13;
  return `${n}${teen ? "th" : (["th", "st", "nd", "rd"][n % 10] ?? "th")}`;
}
const times = (n: number): string => (n === 1 ? "once" : n === 2 ? "twice" : `${n} times`);

/** What one stage reads as in a line: the facts its own entries and gates hold, in the design's words; null when it has none. */
function summaryOf(
  input: TimelineInput,
  stage: {
    column: Column;
    current: boolean;
    /** The stage's own events, and every event of the task, oldest first. */
    events: readonly EventRow[];
    all: readonly EventRow[];
    approvals: readonly ApprovalRow[];
    /** When it began and ended (infinity while it lasts), in ms. */
    start: number;
    end: number;
    left: EventRow | null;
    waits: ReadonlyArray<{ ms: number; open: boolean }>;
  },
): string | null {
  const { column, events } = stage;
  const finished = (name: string) => events.findLast((e) => e.kind === "stage.finished" && e.payload.stage === name && e.payload.status === "passed");
  const counted = (event: EventRow | undefined, key: string): number | null => {
    const list = object(event?.payload.detail)?.[key];
    return Array.isArray(list) ? list.length : null;
  };
  const sentBack = events.filter((e) => e.kind === "transition" && isPlanSendBack(e.payload)).length;
  const facts: string[] = [];
  const notes: string[] = [];

  if (column === "Intake") {
    if (events.some((e) => e.kind === "task.created")) facts.push(`Captured from ${capturedFrom(input.task.source)}`);
    const linked = events.find((e) => e.kind === "jira.linked");
    if (linked) notes.push(`linked to ${str(linked.payload.key) ?? input.task.jira?.key ?? "Jira"}`);
  }
  if (column === "Triage") {
    const criteria = counted(finished("triage"), "criteria");
    if (criteria !== null) facts.push(plural(criteria, "criterion", "criteria"));
    if (criteria !== null && input.plan.estimateMinutes) facts.push(duration(input.plan.estimateMinutes * 60_000));
    const questions = stage.approvals.filter((a) => a.kind === "awaiting_answers").reduce((sum, a) => sum + (Array.isArray(a.requested.questions) ? a.requested.questions.length : 1), 0);
    if (questions > 0) facts.push(plural(questions, "question", "questions"));
  }
  if (column === "Plan") {
    const written = finished("test_design");
    const steps = counted(written, "slices");
    const cases = counted(written, "cases");
    if (steps !== null) facts.push(`${plural(steps, "step", "steps")}${cases === null ? "" : `, ${plural(cases, "test scenario", "test scenarios")}`}`);
  }
  if (sentBack > 0) notes.push(`plan sent back ${times(sentBack)}`);
  const planGate = column === "Plan" ? planGateOf(input.approvals) : null;
  // Said while a person still has to answer the plan: afterwards the comments are no longer news to it.
  const since = planGate && planGate.decision === null ? commentsAround(planGate, input.comments).since : 0;
  if (since > 0) notes.push(`${plural(since, "comment", "comments")} since this plan`);
  if (column === "Plan" && stage.left?.payload.event === "approved") {
    const approved = howOf(input, stage.left, actorOfTransition(input, stage.left));
    notes.push(approved.charAt(0).toUpperCase() + approved.slice(1));
  }

  if (column === "Build") {
    // The plan this visit builds is the latest one when it began; its slices count from that plan's gate on, over every visit (as the card's `buildPhase` counts them).
    const plan = planGateOf(input.approvals.filter((a) => a.createdAt.getTime() <= stage.start));
    const steps = plan ? planStepsOf(plan.requested) : [];
    if (plan && steps.length > 0 && events.some((e) => e.kind === "stage.started")) {
      const committed = new Set(
        stage.all.filter((e) => e.kind === "stage.slice.committed" && e.payload.by !== "ui-designer" && e.at >= plan.createdAt && e.at.getTime() < stage.end).map((e) => String(e.payload.id)),
      );
      const n = Math.min(committed.size, steps.length);
      facts.push(stage.current ? `Phase ${Math.min(n + 1, steps.length)} of ${steps.length}, ${steps[Math.min(n, steps.length - 1)]!.description}` : `${n} of ${steps.length} phases committed`);
    }
  }
  const waited = stage.waits.reduce((sum, w) => sum + w.ms, 0);
  if (waited > 0) {
    const open = stage.waits.some((w) => w.open);
    const place = open && input.queuePosition !== null ? `, ${ordinal(input.queuePosition)} in the queue` : "";
    notes.push(`${open ? "waiting" : "waited"} ${duration(waited)} for a free slot${place}`);
  }

  const line = [facts.join(", "), ...notes].filter((part) => part !== "").join(" · ");
  return line === "" ? null : line;
}

/** The view a page asks for, cut to its page: `stages` keeps the entries of the stage the card is in; `everything` keeps them all. Entries older than `before` only, the newest `limit` of them. */
export function pageOf(journey: Journey, options: { view: "stages" | "everything"; before: Key | null; limit: number }): { stages: TimelineStageView[]; nextCursor: Key | null } {
  const shown = options.view === "everything" ? journey.stages : journey.stages.slice(-1);
  const keyed = shown.flatMap((stage) => stage.entries).sort(compare).filter((entry) => options.before === null || compare(entry, { key: options.before }) < 0);
  const page = keyed.slice(-options.limit);
  const kept = new Set(page.map((entry) => entry.id));
  const nextCursor = keyed.length > page.length ? page[0]!.key : null;
  const last = journey.stages.length - 1;
  return {
    stages: journey.stages.map(({ entries, ...stage }, i) => (options.view === "everything" || i === last ? { ...stage, entries: entries.filter((entry) => kept.has(entry.id)).map(({ key: _key, ...entry }) => entry) } : stage)),
    nextCursor,
  };
}

/** A cursor is a position in the timeline, opaque to the client. */
export const encodeCursor = (key: Key): string => Buffer.from(JSON.stringify(key)).toString("base64url");

/** The position a cursor names; null when it is not one this timeline gave. */
export function decodeCursor(cursor: string): Key | null {
  try {
    const key: unknown = JSON.parse(Buffer.from(cursor, "base64url").toString("utf8"));
    return Array.isArray(key) && key.length === 3 && typeof key[0] === "number" && typeof key[1] === "number" && typeof key[2] === "string" ? [key[0], key[1], key[2]] : null;
  } catch {
    return null;
  }
}
