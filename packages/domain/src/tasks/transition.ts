// The pipeline as a pure function: given a task's state and an event, return the next
// state and what the machine should do next. No database, no I/O, so every path is
// unit tested. The graph is documented in docs/architecture.md.
import { nextRound, type FindingSetRounds } from "@domain/pipeline/finding-sets.ts";
import { verifyProgress } from "@domain/pipeline/verify-progress.ts";
import { type ArchiveReason, type EscalationReason, FACTORY_DEFAULTS, PACKS, RUNNING, RUN_OR_GATE, TERMINAL, type TaskRoute, type TaskState, type TriageOutcome, stronger } from "@hardness/contracts";

/** Failures allowed in one retry loop (verify, e2e, ci) before asking you. */
export const LOOP_CAP = 3;
/** Implementer runs allowed per task, counting test change requests. */
export const IMPLEMENTER_CAP = 10;
/** Build runs a too_complex escalation that committed slices may take: each one commits at least a slice, so a plan's slice count bounds them too. */
export const CONTINUE_CAP = 20;

export type Loop = "verify" | "e2e" | "ci";

/** One failure of a retry loop: what kind it was (`env`, `checks`, `review`, `unanswered`, or the stage's own name) and one line of why. */
export interface Failure {
  kind: string;
  line: string;
}

/** The failures of a loop kept for the escalation that names them: the last ones, since the person reads what just happened. */
const FAILURES_KEPT = 6;

export interface Retries {
  verify: number;
  e2e: number;
  ci: number;
  /** Implementer runs started, plus test change requests. */
  total: number;
  /** Implementer runs taken on a stronger engine after a too_complex escalation: one is all a task gets. */
  stronger: number;
  /** Build runs taken after a too_complex escalation that committed slices: a big plan done a few slices a run (CONTINUE_CAP). */
  continued?: number;
  /** The next implementing run is that one shot; the pipeline reads it as the run starts and the run's own end clears it. */
  strongerNext?: boolean;
  /** Times a plan found wrong in Build, Verify or review went back to the planner: the second goes to a person. */
  planWrong?: number;
  /** Verify runs that failed with no answer at all (the run errored, nothing was found): their own count, so one unanswered run is never read as the loop's third failure. */
  unanswered?: number;
  /** What each loop's failures were since the card last started afresh, for the escalation's reason. */
  failures?: Partial<Record<Loop, Failure[]>>;
  /** The set of blocker findings Build was last sent from Verify, and the rounds it has had on it. */
  findingSet?: FindingSetRounds;
  /** What Verify's last failure named (findings, failing check lines, unmet cases), as keys: the next failure is compared with it (`verifyProgress`). */
  verifyItems?: string[];
  /** Verify failures in a row that fixed nothing of the round before: `verify.stall_rounds` of them ask a person. */
  verifyStalls?: number;
  /** The watch's last fire (head sha plus the last activity it saw): the same key is never acted on twice. Kept across loop-backs. */
  watchKey?: string;
  /** The last head_moved reason (it names the pack's commit and the head) and how many times in a row it came back: Evidence ran again and nothing changed. */
  headMoved?: { reason: string; times: number };
}

/** The watch key of a review card that waits for its PR's checks: the review did not run, and the PR watch sends the card back when they are green. A card that comes back still carrying it was sent back by a person. */
export const CI_WAIT_KEY = "ci-wait";

export const NO_RETRIES: Retries = { verify: 0, e2e: 0, ci: 0, total: 0, stronger: 0 };

export interface Snapshot {
  state: TaskState;
  retries: Retries;
  /** Where a paused or escalated task goes when it continues. */
  resumeTo: TaskState | null;
  /** Which graph the task walks: the feature pipeline, setup only, or one of the PR task routes. */
  route: TaskRoute;
}

export type StageOutcome = "pass" | "fail" | "needs_input" | "test_change" | "escalated";

export type PipelineEvent =
  /** `setup` when the repo has no luna.yaml yet: the setup gate runs before triage. */
  | { type: "start"; setup?: boolean }
  /** Intake found the card short of a repository, a reachable reporter or text: it waits at `awaiting_setup` (context gate), no stage runs. */
  | { type: "needs_context" }
  /** The context gate has what it asked for: the card goes on as a start would (through setup when the repo has no luna.yaml). */
  | { type: "context_given"; setup?: boolean }
  /** The card is a report of another card (or of a backlog item): it closes, with nothing left to run. */
  | { type: "merged" }
  /** `triage` is the outcome triage picked; absent means `plan`. */
  | { type: "stage_done"; outcome: StageOutcome; /** Build stopped because its minutes, iterations or tokens are spent: the gate it ends at is the typed kind `budget`, whatever label the decision gave (that label still steers the retries before it). */ budgetSpent?: boolean; /** Verify itself failed without an answer (the run errored, nothing was found in the code): it runs again, and Build is not asked to fix what nobody found. */ unanswered?: boolean; /** What this failed run was, kept for the escalation that names the loop's failures. */ failure?: Failure; /** For delivering and ci_watch: the card's own PR is already merged, so the card shipped. */ merged?: boolean; /** Verify's blocker set (`blockerSetKey`) and `verify.build_rounds`: the same set back after that many rounds escalates. */ findingSet?: string; buildRounds?: number; /** For verifying: what failed as keys (`verifyItems`). When present, only rounds with no progress count, `stallRounds` (verify.stall_rounds) of them in a row ask a person. */ items?: string[]; stallRounds?: number; /** For verifying: everything that failed was the environment (a killed check): Verify runs again on its own cap, and the round counts nothing. */ envOnly?: boolean; /** For e2e: the design parity review leaves something for a person (open findings, or it was not sure), so the card waits at the design sign-off; `design` marks a failure that is a design blocker set. */ designGate?: boolean; design?: boolean; /** The failures the loop of this stage may have before a person is asked (`verify.e2e_rounds`, `verify.ci_rounds`); `LOOP_CAP` when absent. */ loopCap?: number; /** For evidence: the repository keeps the preview gate (`ship.preview: on`). */ preview?: boolean; /** For shipping: the merge did not happen because the PR is not ready; the watch runs again. */ notReady?: boolean; /** For delivering: the merge onto a stacked card's new base is kept on its branch, and the code it needs is Build's to write (a parent's new port methods); it counts as a CI round. */ rebuild?: boolean; /** For reviewing_memory: the retro has proposals a person is asked about. */ proposals?: boolean; /** For a head_moved escalation: the media are made again from a new browser run. */ refresh?: "media" | "verify"; reason?: string; escalation?: EscalationReason; /** For an implementing escalation: the run committed at least one slice the run before it had not. */ progressed?: boolean; /** For an implementing too_complex escalation: the ledger shows no real attempts, the work was landing, or the failures were the environment's, so the stronger engine is not tried (`strongerVerdict`). */ noStronger?: boolean; triage?: TriageOutcome }
  /** Ends the task without shipping or closing it: from any state that has not ended. */
  | { type: "archive"; reason: ArchiveReason }
  /** A card archived as `pr_closed` whose PR GitHub says is open: it watches its PR again (`Pipeline.restore` checks the PR and makes the workspace). */
  | { type: "restore" }
  | { type: "answered" }
  /** A conversation outcome's reply was approved at its gate: the reply goes where the card came from and the card ends closed. */
  | { type: "replied" }
  /** `gate: "ship_approval"` says the answer is to the release question the watch asked, not to the preview gate. */
  | { type: "approved"; gate?: "ship_approval" }
  /** `from` says which stage opened the gate: `triage` (a reply or an archive to confirm) or `plan` (the plan stage's scenarios). */
  /** `note` says the person wrote why: a review's draft sent back with one is reviewed again. */
  | { type: "sent_back"; from?: "triage" | "plan"; gate?: "ship_approval"; note?: boolean }
  | { type: "rate_limited" }
  | { type: "window_reset" }
  | { type: "abort" }
  /** The PR watch saw the PR of a card at `pr_watch`: merged or closed ends the card, `responded` sends it back to the stage its route started with. */
  | { type: "pr_watch"; what: "merged" | "closed" | "responded"; /** For `responded`: the head and activity the watch acted on, kept so the same key never fires twice; a person's key press has none. */ key?: string }
  /** A Luna Notch Stop while the task waits at a gate: it escalates as "stopped" (the pipeline sends it for notch tasks only). */
  | { type: "stop" }
  /** The stage loop threw outside any stage (a DB hiccup, a pool timeout): the task must not stay "running". */
  | { type: "crash"; error: string }
  /** The task spent past its ceiling; `reason` is the budget line shown on the board. */
  | { type: "over_budget"; reason: string }
  /** A session on someone's Mac takes a draft (RFC 0015); it runs no stage here and no gate opens. */
  | { type: "session_taken" }
  /** The session lets go, or a person's click ends its hold: the ticket is a draft again. */
  | { type: "session_released" }
  /** A person moved the ticket to Done. The session's own "done" closes nothing. */
  | { type: "session_finished" }
  /** The machine read on GitHub that the session's PR was merged. */
  | { type: "session_merged" };

/** The events of a ticket's session. */
export const SESSION_EVENTS = ["session_taken", "session_released", "session_finished", "session_merged"] as const satisfies readonly PipelineEvent["type"][];

/** A state a stage runs in, on the feature route: the running states, and the two that can hold a stage as well as a gate. */
const runsStage = (task: Snapshot): boolean => RUNNING.has(task.state) || (task.route === "feature" && RUN_OR_GATE.has(task.state));

/** What the machine does after a transition. */
export type Effect =
  | { kind: "run"; stage: TaskState }
  | { kind: "wait"; gate: TaskState }
  | { kind: "pause" }
  | { kind: "done" }
  /** A plain state change: no stage runs, no approval gate opens. */
  | { kind: "move" };

export interface Step extends Snapshot {
  effect: Effect;
  /** Why the task was escalated, for the board. */
  reason?: string;
  /** Why the task was archived, when it was. */
  archiveReason?: ArchiveReason;
  /** The typed reason an escalating stage gave, when it gave one. */
  escalation?: EscalationReason;
  /** The failures a retry loop's cap was reached on, kind and line each, for the approval to show. */
  failures?: Failure[];
}

/** A step before the route is stamped on it: what the graph functions build. */
type Move = Omit<Step, "route">;

export class TransitionError extends Error {
  constructor(task: Snapshot, event: PipelineEvent) {
    super(`cannot apply "${event.type}" while the task is ${task.state}`);
    this.name = "TransitionError";
  }
}

/** A session on someone's Mac holds the ticket: it ends first. */
export class LocalSessionError extends TransitionError {
  readonly code = "local_session";
  constructor(task: Snapshot, event: PipelineEvent) {
    super(task, event);
    this.name = "LocalSessionError";
    this.message = `a session on someone's Mac holds this ticket: end the session before "${event.type}"`;
  }
}

const run = (stage: TaskState, retries: Retries): Move => ({
  state: stage,
  retries,
  resumeTo: null,
  effect: { kind: "run", stage },
});

const wait = (gate: TaskState, retries: Retries): Move => ({
  state: gate,
  retries,
  resumeTo: null,
  effect: { kind: "wait", gate },
});

const move = (state: TaskState, retries: Retries): Move => ({
  state,
  retries,
  resumeTo: null,
  effect: { kind: "move" },
});

const done = (retries: Retries): Move => ({ state: "closed", retries, resumeTo: null, effect: { kind: "done" } });

/** Stops and asks you. On guidance, the task continues at `resumeTo`. */
const escalate = (reason: string, resumeTo: TaskState, retries: Retries): Move => ({
  ...wait("escalated", retries),
  resumeTo,
  reason,
});

function enterImplementing(retries: Retries): Move {
  if (retries.total >= IMPLEMENTER_CAP) {
    return escalate(`implementer used all ${IMPLEMENTER_CAP} runs`, "implementing", retries);
  }
  return run("implementing", { ...retries, total: retries.total + 1 });
}

const withFailure = (retries: Retries, loop: Loop, failure: Failure | undefined): Retries =>
  failure ? { ...retries, failures: { ...retries.failures, [loop]: [...(retries.failures?.[loop] ?? []), failure].slice(-FAILURES_KEPT) } } : retries;

function loopFailed(task: Snapshot, loop: Loop, set?: { key: string; buildRounds: number }, cap: number = LOOP_CAP, failure?: Failure): Move {
  const retries: Retries = withFailure({ ...task.retries, [loop]: task.retries[loop] + 1 }, loop, failure);
  if (set) {
    const round = nextRound(task.retries.findingSet, set.key, set.buildRounds);
    retries.findingSet = round.set;
    if (round.escalate) return escalate(`the same findings came back after ${round.set.rounds} round${round.set.rounds === 1 ? "" : "s"} of Build`, "implementing", retries);
  }
  if (retries[loop] >= cap) {
    // The cap's own failures, by kind: "failed 3 times" alone hides whether they were the environment, the checks or the review.
    // A run that never answered is on the list too, so the list can be longer than the loop's own count; the reason counts what it names.
    const failures = retries.failures?.[loop] ?? [];
    const named = failures.length > 0 ? `: ${failures.map((f) => `${f.kind} (${f.line})`).join("; ")}` : "";
    return { ...escalate(`${loop} failed ${Math.max(retries[loop], failures.length)} times${named}`, "implementing", retries), ...(failures.length > 0 ? { failures } : {}) };
  }
  return enterImplementing(retries);
}

/** A Verify failure that names what failed. Build gets every round it makes progress on (the implementer's run cap and the budget still stop it);
 *  a person is asked only after `stallRounds` rounds in a row in which nothing of the round before was fixed. */
function verifyFailed(task: Snapshot, items: readonly string[], stallRounds: number, failure?: Failure): Move {
  const round = verifyProgress(task.retries.verifyItems, items);
  const stalls = round.progress ? 0 : (task.retries.verifyStalls ?? 0) + 1;
  const retries: Retries = { ...withFailure({ ...task.retries, verify: task.retries.verify + 1 }, "verify", failure), verifyItems: [...new Set(items)].sort(), verifyStalls: stalls };
  if (stalls >= stallRounds) {
    const named = round.still.slice(0, 5).join("; ") + (round.still.length > 5 ? `; and ${round.still.length - 5} more` : "");
    return escalate(`verify found the same problems again after ${stalls} round${stalls === 1 ? "" : "s"} of Build: ${named}`, "implementing", retries);
  }
  return enterImplementing(retries);
}

function testChangeRequested(task: Snapshot): Move {
  const retries = { ...task.retries, total: task.retries.total + 1 };
  if (retries.total >= IMPLEMENTER_CAP) {
    return escalate(`implementer used all ${IMPLEMENTER_CAP} runs`, "test_design", retries);
  }
  return run("test_design", retries);
}

/** Continues an escalated task with a fresh retry budget. */
function resume(task: Snapshot): Move {
  const target = task.resumeTo ?? "implementing";
  return target === "implementing" ? enterImplementing(NO_RETRIES) : run(target, NO_RETRIES);
}

export function transition(task: Snapshot, event: PipelineEvent): Step {
  return { ...next(task, event), route: task.route };
}

function next(task: Snapshot, event: PipelineEvent): Move {
  const { state, retries } = task;
  if (state === "in_session") return inSession(task, event);

  switch (event.type) {
    case "session_taken":
      if (state === "draft" && task.route === "feature") return move("in_session", retries);
      break;
    case "restore":
      // An archived card whose PR is open after all (`Pipeline.restore` checks why it was archived, and GitHub): a feature card goes back to its ship
      // watch, a PR card to watching its PR.
      if (state !== "archived") break;
      return task.route === "feature" ? run("awaiting_ship", retries) : move("pr_watch", retries);
    case "archive":
      if (TERMINAL.has(state)) break;
      return { state: "archived", retries, resumeTo: null, effect: { kind: "done" }, reason: event.reason, archiveReason: event.reason };
    case "crash":
      if (runsStage(task)) return escalate(`stage loop crashed: ${event.error}`, state, retries);
      break;
    case "over_budget":
      if (runsStage(task)) return escalate(event.reason, state, retries);
      break;
    case "abort":
      if (runsStage(task)) return escalate("aborted", state, retries);
      if (state === "paused_rate_limit" && task.resumeTo) {
        return escalate("aborted", task.resumeTo, retries);
      }
      break;
    case "stop": {
      const stage = gateStage(task);
      if (stage) return escalate("stopped", stage, retries);
      break;
    }
    case "rate_limited":
      if (runsStage(task)) {
        return { state: "paused_rate_limit", retries, resumeTo: state, effect: { kind: "pause" } };
      }
      break;
    case "window_reset":
      if (state === "paused_rate_limit" && task.resumeTo) return run(task.resumeTo, retries);
      break;
    case "start":
      // A feature on a repo with no luna.yaml yet runs the setup gate before its own entry.
      if (state === "draft" && task.route !== "config") return run(task.route === "feature" && event.setup ? "setup" : ENTRY[task.route], retries);
      break;
    case "merged":
      if (TERMINAL.has(state)) break;
      return done(retries);
    case "needs_context":
      if ((state === "draft" || state === "awaiting_setup") && task.route === "feature") return wait("awaiting_setup", retries);
      // A config proposal is made already at the gate: no stage runs, the new luna.yaml is what waits.
      if (state === "draft" && task.route === "config") return wait("awaiting_setup", retries);
      break;
    case "context_given":
      if (state === "awaiting_setup" && task.route === "feature") return run(event.setup ? "setup" : ENTRY[task.route], retries);
      break;
    case "answered":
      if (state === "awaiting_answers") return run(task.resumeTo ?? "triage", retries);
      break;
    case "replied":
      if (state === "awaiting_approval" && task.route === "feature") return done(retries);
      break;
    case "approved":
      return approved(task, event);
    case "sent_back":
      if (state === "awaiting_setup" && task.route !== "config") return run("setup", retries);
      // A review draft sent back with a note is written again with it; with none it is dropped, and the card watches the PR.
      if (task.route === "review" && state === "awaiting_ship") return event.note ? run("reviewing", retries) : move("pr_watch", retries);
      // A verdict that was not posted (the PR moved, GitHub refused it) is reviewed again on the PR as it is now; nothing is posted. The
      // watch key stays, so what the watch already acted on does not fire again.
      if (task.route === "review" && state === "escalated" && task.resumeTo === "shipping") return run("reviewing", { ...NO_RETRIES, ...(retries.watchKey ? { watchKey: retries.watchKey } : {}) });
      if (task.route !== "feature") break;
      // The ship gate is a preview: a note sends it back to Evidence, which makes the pack again.
      if (state === "awaiting_ship") return event.gate === "ship_approval" ? run("awaiting_ship", retries) : run("evidence", retries);
      if (state === "awaiting_approval") return run(event.from === "triage" ? "triage" : "test_design", retries);
      if (state === "awaiting_test_check") return run("test_design", retries);
      // A note at the design sign-off builds again, on the implementer's runs (as a test-change request counts), not the browser loop's.
      if (state === "awaiting_design") return enterImplementing(retries);
      // An escalation a person sends back is a plan they judge wrong: the card is planned again (the reason rides on the decision), rather than
      // only approved, which reruns the stage that stopped on the same plan.
      if (state === "escalated") return run("test_design", NO_RETRIES);
      break;
    case "pr_watch":
      if (state === "pr_watch") return event.what === "responded" ? watchAgain(task, event.key) : { ...done(retries), reason: event.what === "merged" ? "the PR was merged" : "the PR was closed" };
      break;
    case "stage_done":
      return stageDone(task, event);
  }
  throw new TransitionError(task, event);
}

/** What a ticket a session holds takes: the session's endings. Anything else is refused, so no stage, clock or gate reaches it. */
function inSession(task: Snapshot, event: PipelineEvent): Move {
  switch (event.type) {
    case "session_released":
      return move("draft", task.retries);
    case "session_finished":
      return done(task.retries);
    case "session_merged":
      return { ...done(task.retries), reason: "the PR was merged" };
    case "start":
    case "archive":
    case "merged":
      throw new LocalSessionError(task, event);
    default:
      throw new TransitionError(task, event);
  }
}

/**
 * The PR answered (new commits, a reply, a red check) while the card watched it: the card runs its route's first stage again. The counters of the
 * rounds before start from zero, or a card that once used its CI failures or implementer runs would escalate on the first miss of the next round; only
 * the watch key stays, so the same activity does not fire again.
 */
function watchAgain(task: Snapshot, key: string | undefined): Move {
  const watchKey = key ?? task.retries.watchKey;
  const retries: Retries = { ...NO_RETRIES, ...(watchKey ? { watchKey } : {}) };
  return run(task.route === "review" ? "reviewing" : task.route === "address" ? "addressing" : "ci_watch", retries);
}

/** The stage that opened the gate a task waits at, which a stopped task re-runs when retried; null when it is not at an `awaiting_*` gate. */
function gateStage(task: Snapshot): TaskState | null {
  switch (task.state) {
    case "awaiting_setup":
      return "setup";
    case "awaiting_answers":
      return task.resumeTo ?? "triage";
    case "awaiting_approval":
    case "awaiting_test_check":
      return "test_design";
    case "awaiting_design":
      return "e2e";
    case "awaiting_ship":
      return task.route === "review" ? "reviewing" : "evidence";
    default:
      return null;
  }
}

/** The first stage each route runs when a task starts. */
/** A `config` route has none: its card is made at its gate and never starts a stage. */
const ENTRY: Record<Exclude<TaskRoute, "config">, TaskState> = {
  feature: "triage",
  setup: "setup",
  ci_fix: "ci_watch",
  review: "reviewing",
  address: "addressing",
};

function approved(task: Snapshot, event: PipelineEvent): Move {
  const { state, retries } = task;
  if (state === "escalated") return resume(task);
  if (task.route === "review") {
    // The verdict gate: `a` posts the APPROVE / REQUEST_CHANGES review.
    if (state === "awaiting_ship") return run("shipping", retries);
    throw new TransitionError(task, event);
  }
  // The setup gate: a setup-only task is done; a feature goes on to its own entry.
  if (state === "awaiting_setup") return task.route === "setup" || task.route === "config" ? done(retries) : run("triage", retries);
  if (task.route !== "feature") throw new TransitionError(task, event);
  switch (state) {
    // The one approval, after the plan stage's scenarios; awaiting_test_check is the legacy gate.
    case "awaiting_approval":
    case "awaiting_test_check":
      return enterImplementing(retries);
    case "awaiting_ship":
      // The ship approval (the release question the watch asked) starts the merge; the preview gate publishes the pack and starts the watch.
      return run(event.type === "approved" && event.gate === "ship_approval" ? "shipping" : "awaiting_ship", retries);
    case "awaiting_design":
      return run("delivering", retries);
    case "reviewing_memory":
      return done(retries);
    default:
      throw new TransitionError(task, event);
  }
}

/**
 * The PR routes. `ci_fix` and `address` share one loop once a fix is on its way: implementing,
 * the project's checks, a push, then the PR's CI again. `review` posts a comment review and
 * closes, unless it has a verdict to post, which waits at `awaiting_ship` for you.
 */
function prStageDone(task: Snapshot, event: Extract<PipelineEvent, { type: "stage_done" }>): Move {
  const { state, retries } = task;
  const { outcome } = event;
  if (task.route === "review") {
    switch (state) {
      case "reviewing":
        // A run with nothing to post (a re-review with no new commit and no thread to answer) goes back to watching: the PR is still open.
        // A review that waits for the PR's checks watches the PR too, under the wait's own mark.
        if (outcome === "pass" && event.reason === "ci_wait") return move("pr_watch", { ...retries, watchKey: CI_WAIT_KEY });
        if (outcome === "pass") return event.reason === "verdict" ? wait("awaiting_ship", retries) : move("pr_watch", retries);
        if (outcome === "fail") return escalate("review failed", "reviewing", retries);
        break;
      case "shipping":
        if (outcome === "pass") return move("pr_watch", retries);
        if (outcome === "fail") return escalate("posting the verdict failed", "shipping", retries);
        break;
    }
    throw new TransitionError(task, event);
  }
  switch (state) {
    case "addressing":
      // The round pushed, replied and resolved itself (pr-address.ts); the CI watch follows, as on every PR card.
      if (outcome === "pass") return run("ci_watch", retries);
      if (outcome === "fail") return escalate("addressing the threads failed", "addressing", retries);
      break;
    case "ci_watch":
      // Green is not the end: the card waits in Ship until the PR is merged or closed.
      if (outcome === "pass") return move("pr_watch", retries);
      if (outcome === "fail") return loopFailed(task, "ci", undefined, event.loopCap, event.failure);
      break;
    case "implementing":
      if (outcome === "pass") return run("verifying", retries);
      if (outcome === "fail") return enterImplementing(retries);
      // A PR task has no plan to send a test change back to: a person decides, with the request as the reason (FB-004).
      if (outcome === "test_change") return escalate(`a locked test must change, and this task has no plan to re-plan: ${event.reason ?? "no reason given"}`, "implementing", retries);
      break;
    case "verifying":
      if (outcome === "pass") return run("delivering", retries);
      if (outcome === "fail") return loopFailed(task, "verify");
      break;
    case "delivering":
      if (outcome === "pass") return run("ci_watch", retries);
      if (outcome === "fail") return escalate("push failed", "delivering", retries);
      break;
  }
  throw new TransitionError(task, event);
}

function stageDone(task: Snapshot, event: Extract<PipelineEvent, { type: "stage_done" }>): Move {
  const { state } = task;
  // The stronger engine's one run is over whichever way it ended.
  const { strongerNext: _spent, ...retries } = task.retries;
  const { outcome } = event;

  // The agent stopped on purpose and says why: a human decides, so no retry is spent.
  if (outcome === "escalated" && (RUNNING.has(state) || (task.route === "feature" && state === "awaiting_ship"))) {
    // A plan that cannot be built as written goes back to the planner (the plan stage) with the evidence and the record as triage left it; the
    // second time on the same card a person decides. The implementer's runs are kept (its cap still bounds the card), but the Verify, browser and
    // CI loops start again: their failures were against the old plan, and carried over they would stop the new one on its first finding before
    // Build had a round on it. On a PR route there is no plan to redo, and triage and setup have none.
    if (event.escalation === "plan_wrong" && task.route === "feature" && state !== "triage" && state !== "setup" && state !== "test_design" && (retries.planWrong ?? 0) < 1) {
      const { findingSet: _old, ...kept } = retries;
      return { ...run("test_design", { ...kept, verify: 0, e2e: 0, ci: 0, unanswered: 0, failures: {}, planWrong: (retries.planWrong ?? 0) + 1 }), reason: event.reason, escalation: "plan_wrong" };
    }
    // The PR head moved after the evidence pack was made: Evidence runs again, retries kept; its format is kept too.
    // From the watch or the merge; a fix that changed what a scenario shows asks for a new browser run first, and Evidence re-makes the media from it.
    if (event.escalation === "head_moved" && task.route === "feature" && (state === "shipping" || state === "awaiting_ship")) {
      // The same reason twice means the pack and the head are where they were: Evidence made the same pack, so a person looks (`certainRepeat`'s rule for a stage that escalates).
      const reason = event.reason ?? "";
      const times = retries.headMoved?.reason === reason ? retries.headMoved.times + 1 : 1;
      const counted: Retries = { ...retries, headMoved: { reason, times } };
      if (times >= 2) return escalate(`stuck: the PR head moved and Evidence ran again, but the same move came back, so another run would end the same way: ${reason.slice(0, 300)}`, "evidence", counted);
      return { ...run(event.refresh === "verify" ? "verifying" : event.refresh === "media" ? "e2e" : "evidence", counted), reason: event.reason };
    }
    // Too complex, but the run committed slices: a big plan that needs more than one run. It goes on, on the same engine, while each run
    // commits something; a run that commits nothing falls through to the stronger engine's one shot and then to a person.
    if (event.escalation === "too_complex" && state === "implementing" && event.progressed === true && (retries.continued ?? 0) < CONTINUE_CAP) {
      return { ...run("implementing", { ...retries, continued: (retries.continued ?? 0) + 1 }), reason: event.reason };
    }
    // Too complex for the default engine: one more run on the pack's stronger one before a person is asked.
    if (event.escalation === "too_complex" && state === "implementing" && (retries.stronger ?? 0) < 1 && event.noStronger !== true && retries.total < IMPLEMENTER_CAP && stronger(PACKS.implementing)) {
      return { ...run("implementing", { ...retries, total: retries.total + 1, stronger: (retries.stronger ?? 0) + 1, strongerNext: true }), reason: event.reason };
    }
    return { ...escalate(event.reason || `${state} escalated`, state, retries), ...(event.escalation || event.budgetSpent ? { escalation: event.budgetSpent ? ("budget" as const) : event.escalation! } : {}) };
  }
  if (task.route !== "feature" && task.route !== "setup") return prStageDone(task, event);

  // The card's own PR merged while it was outside the ship watch: it shipped, so it goes to the retro the way a merge the watch saw does.
  if (outcome === "pass" && event.merged === true && task.route === "feature" && (state === "delivering" || state === "ci_watch")) return run("reviewing_memory", retries);

  switch (state) {
    case "setup":
      if (outcome === "pass") return wait("awaiting_setup", retries);
      if (outcome === "fail") return escalate("setup failed", "setup", retries);
      break;
    case "triage":
      // A reply or an archive waits for one click; everything else goes to the plan stage.
      if (outcome === "pass") return event.triage === "conversation" || event.triage === "archive" ? wait("awaiting_approval", retries) : run("test_design", retries);
      if (outcome === "needs_input") return wait("awaiting_answers", retries);
      if (outcome === "fail") return escalate("triage failed", "triage", retries);
      break;
    case "test_design":
      if (outcome === "pass") return wait("awaiting_approval", retries);
      if (outcome === "needs_input") return { ...wait("awaiting_answers", retries), resumeTo: "test_design" };
      if (outcome === "fail") return escalate("test design failed", "test_design", retries);
      break;
    case "implementing":
      if (outcome === "pass") return run("verifying", retries);
      if (outcome === "test_change") {
        // The request's reason rides on the move, so the board says why the card went back to be planned.
        const moved = testChangeRequested(task);
        return moved.reason || !event.reason ? moved : { ...moved, reason: event.reason };
      }
      if (outcome === "fail") return enterImplementing(retries);
      break;
    case "verifying":
      if (outcome === "pass") return run("e2e", retries);
      if (outcome === "fail" && (event.unanswered || event.envOnly)) {
        // Its own counter: a run that never answered, or failed only on the environment, is not one of the loop's failures, and Build has nothing to fix.
        const again: Retries = withFailure({ ...retries, unanswered: (retries.unanswered ?? 0) + 1 }, "verify", event.failure);
        const times = again.unanswered ?? 0;
        const what = event.envOnly ? `verify failed on the environment ${times} times` : `verifying could not answer ${times} times`;
        return times >= LOOP_CAP ? escalate(`${what}${event.failure ? `: ${event.failure.line}` : ""}`, "verifying", again) : run("verifying", again);
      }
      if (outcome === "fail" && event.items && event.items.length > 0) return verifyFailed(task, event.items, event.stallRounds ?? FACTORY_DEFAULTS.verify.stall_rounds, event.failure);
      if (outcome === "fail") return loopFailed(task, "verify", event.findingSet ? { key: event.findingSet, buildRounds: event.buildRounds ?? FACTORY_DEFAULTS.verify.build_rounds } : undefined, LOOP_CAP, event.failure);
      break;
    case "e2e":
      if (outcome === "pass") return event.designGate === true ? wait("awaiting_design", retries) : run("delivering", retries);
      if (outcome === "fail" && event.design === true) {
        // A design blocker set that keeps coming back, or the browser loop's cap on design failures, is a person's call at the sign-off, not an escalation.
        const moved = loopFailed(task, "e2e", event.findingSet ? { key: event.findingSet, buildRounds: event.buildRounds ?? FACTORY_DEFAULTS.verify.build_rounds } : undefined, event.loopCap, event.failure);
        return moved.state === "escalated" ? { ...wait("awaiting_design", moved.retries), reason: moved.reason } : moved;
      }
      if (outcome === "fail") return loopFailed(task, "e2e", undefined, event.loopCap, event.failure);
      break;
    case "delivering":
      if (outcome === "pass") return run("ci_watch", retries);
      if (outcome === "fail" && event.rebuild === true) return loopFailed(task, "ci", undefined, event.loopCap, event.failure);
      if (outcome === "fail") return escalate("deliver failed", "delivering", retries);
      break;
    case "ci_watch":
      if (outcome === "pass") return run("evidence", retries);
      if (outcome === "fail") return loopFailed(task, "ci", undefined, event.loopCap, event.failure);
      break;
    case "evidence":
      // With the preview on a person approves the pack before anything is public, and the watch starts at the approval; otherwise Evidence has published it and the watch starts at once.
      if (outcome === "pass") return event.preview === true ? wait("awaiting_ship", retries) : run("awaiting_ship", retries);
      // Evidence shows less and says why; it never sends a card back to Build. A failure here is a card with no workspace, or a stage that broke: a person is asked, and the card resumes at Evidence.
      if (outcome === "fail") return escalate(event.reason || "evidence failed", "evidence", retries);
      break;
    case "awaiting_ship":
      // The watch: it ends with a merge to make, a question for a person, or a failure.
      if (outcome === "pass") return run("shipping", retries);
      if (outcome === "needs_input") return wait("awaiting_ship", retries);
      if (outcome === "fail") return escalate("the ship watch failed", "awaiting_ship", retries);
      break;
    case "shipping":
      if (outcome === "pass") return run("reviewing_memory", retries);
      if (outcome === "fail" && event.notReady === true) return run("awaiting_ship", retries);
      if (outcome === "fail") return escalate("ship failed", "shipping", retries);
      break;
    case "reviewing_memory":
      // The retro: the change is merged, so it is a bonus. Only a retro with proposals waits for a person; one that breaks closes the card and keeps the reason.
      if (outcome === "pass") return event.proposals === true ? wait("reviewing_memory", retries) : done(retries);
      return { ...done(retries), ...(event.reason ? { reason: event.reason } : {}) };
  }
  throw new TransitionError(task, event);
}
