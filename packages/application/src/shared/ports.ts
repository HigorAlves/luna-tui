import type {
  ArtifactKind,
  Effort,
  EngineId,
  Finding,
  NeedsInputItem,
  PlanContext,
  RequestedAction,
  RunInfo,
  TaskState,
  TokensIn,
  VerifyDesignReport,
} from "@hardness/contracts";

import { HELPER_EVENT_KINDS } from "@hardness/domain/build";
import type { ApprovalRow, TaskRow } from "@hardness/domain/tasks";
import type { StageOutcome } from "@hardness/domain/tasks";

/** The rows a running stage may log through `emit`: the diagram's names for facts only it knows. Never a kind other code acts on (`transition`, `task.reply`...). */
export const EMITTABLE = ["ship.event", "ship.ready", "ship.approval_needed", "evidence.published", "evidence.stale", "scenario.red", "scenario.red_check", "build.checkpoint", "build.alive", "build.run_slot_waiting", "build.run_slot", "build.sweep_reused", "build.sweep_failed", "build.sweep_red_on_base", "build.rebased_on_default", "card.on_latest_default", "card.base_stays", "build.tests_commit_remapped", "card.conflicts_settled", "build.base_answer", "verify.base_answer", "ci.reproduce_dropped", "scenario.green", "sla.reminder", "sla.escalated", "evidence.edited", "ship.override", "sandbox.egress_blocked", "guard.blocked", "guard.flagged", "guard.suspicious", "guard.more", "guard.skipped", "sandbox.installed", "design.mcp_call", "design.run", "build.phase", "build.writer", "stage.activity", "stage.ship_waiting", ...HELPER_EVENT_KINDS] as const;
export type EmittableKind = (typeof EMITTABLE)[number];

export interface StageContext {
  task: TaskRow;
  stage: TaskState;
  /** 1 for the first run of this stage on this task. */
  attempt: number;
  /** The stage run's id, used for its container name and run folder. */
  runId: string;
  /** Everything decided on this task so far, oldest first: answers, approvals, guidance. */
  approvals: ApprovalRow[];
  /** For the plan stage after a plan was found wrong in Build, Verify or review: who raised it and the evidence (data, flattened and capped). */
  replan?: NonNullable<PlanContext["replan"]>;
  /** For implementing: the commit the card's first implementing run started from, read from the machine's own `stage_runs` rows (never an event row, never a ref): the scope base when there is no tests commit. */
  firstInputCommit?: string;
  /** For implementing and verifying: the sha of the tests commit the machine itself made on an earlier run of this card (kept on that run's finish row); the tests step trusts no other, and Verify is told its files are the harness's. */
  testsCommit?: string;
  /** For implementing: the scenarios the tests step recorded as already holding (no test was asked for them), from the same finish row as `testsCommit`. */
  testsHoldsToday?: string[];
  /** For implementing: a plan was approved after the tests commit was made (a re-plan): a scenario it added has no tag in that commit. */
  planChangedSinceTests?: boolean;
  /** For implementing: locked test files a person approved changing (the plan approved after the implementer's test change named them). */
  unlockedTests?: string[];
  /** For implementing: the commands the gate_resolve decision granted for this one run. */
  grantedCommands?: string[];
  /** For implementing: the parts of the same ticket in other repositories this card depends on, with an open PR (`Pipeline.dependencyChanges`). */
  dependencyChanges?: { repo: string; pr: string; summary: string; diff: string }[];
  /** For implementing: files outside the plan that earlier Build runs of the card declared, in runs whose scope did not fail: still declared now. */
  acceptedOutOfMap?: string[];
  /** The commit the card's last passed Build run ended on: its scope check passed there. */
  passedBuildCommit?: string;
  /** For implementing: the minutes Build's budget has left; a run's time limit is the smaller of its own and this. */
  budgetMinutes?: number;
  /** For delivering: what the draft PR's body is fed, from the rows of the stages before it (the open findings, the files outside the map, each scenario's test file). */
  prFacts?: { findings: Finding[]; outOfMap: Array<{ path: string; reason: string }>; tests: Map<string, string>; /** One part of a ticket across repositories: its position, the ticket and the other parts' open PRs. */ parts?: { n: number; of: number; ticket: string | null; others: Array<{ repo: string; pr: string }> }; /** The last browser run's design block with the sign-off's waivers, and the findings kept at sign-off. */ design?: { report: VerifyDesignReport; kept: number } };
  /** For delivering and ci_watch: the numbers of the PRs the machine opened for this card, oldest first (its `pr.opened` rows). A merged one means the card shipped. */
  recordedPrs?: number[];
  /** Findings from the latest verifying run, fed to the next implementing attempt. */
  priorFindings?: Finding[];
  /** For triage, sent round once: the record fields its last answer left out (recordGaps' agent fields), told to it as the machine's own line. */
  triageMissing?: string[];
  /** Aborted when you abort the task; the runner should stop its container. */
  signal: AbortSignal;
  /** Set after a restart found the stage's container still running: wait on it, do not start another. `engine` is the one it started on. */
  resume?: { container: string; inputCommit: string | null; engine?: EngineId | null };
  /** What the review's risk read suggests for this run: used only where the task and luna.yaml name no engine or effort for the pack. */
  suggested?: { engine?: EngineId; effort?: Effort };
  /** The engine to run on over the usual pick: the next of the pack's fallbacks after a usage limit. */
  engine?: EngineId;
  /** Tells the machine the container's name, the commit it started from and the engine it runs on, as soon as they are known. */
  started?: (facts: { container: string; inputCommit: string | null; engine?: EngineId }) => Promise<void>;
  /** Tells the machine the container of a council or question-council sub-run (its own `started` is withheld, since that one is the stage's), so a restart can remove it. */
  subStarted?: (facts: { container: string }) => Promise<void>;
  /** Puts a line on the task's activity while the stage runs (`stage.note`): a wait, a fallback, anything the run should say before it ends. */
  note?: (text: string) => Promise<void>;
  /** Logs a row the v2.2 diagram names (`ship.ready`, `ship.event`...) while the stage runs; the payload is ids, counts and enum values only. */
  emit?: (kind: EmittableKind, payload: Record<string, unknown>) => Promise<void>;
  /** What the stage container needs in its environment to continue this run's trace (the
   *  telemetry's `childEnv()`); empty when nothing is traced. The pack runner passes it as the
   *  sandbox's `extraEnv`. */
  traceEnv?: Record<string, string>;
}

export interface StageResult {
  outcome: StageOutcome;
  /** The run hit a usage limit; the task pauses instead of failing. */
  rateLimited?: boolean;
  /** Stage output worth keeping: triage's brief or questions, a summary, an error. */
  detail?: Record<string, unknown>;
  /** The task's branch and worktree, recorded by the first stage that creates them. */
  workspace?: { branch: string; worktreePath: string };
  /** Events the pack logged, stored as `stage.<kind>` on the run. */
  events?: Array<{ at: string; kind: string; payload: Record<string, unknown> }>;
  /** Files the pack produced, already copied; `path` is absolute on the host. */
  artifacts?: Array<{ kind: ArtifactKind; path: string; label: string; sha256: string }>;
  usage?: { turns: number | null; costUsd: number | null; /** The runtime's own count; null where it cannot report one. */ tokens?: TokensIn | null };
  /** Questions for the gate; shown as the approval's `questions`. */
  needsInput?: NeedsInputItem[];
  /** Outward actions awaiting approval; shown as the approval's `actions`. */
  requested?: RequestedAction[];
  findings?: Finding[];
  /** Facts stored on this run's `stage_runs` row. */
  run?: {
    containerId?: string;
    transcriptPath?: string;
    inputCommit?: string;
    outputCommit?: string;
    /** What the run's result.json named it ran on, and its fingerprint. */
    info?: RunInfo;
  };
}

/** Lets someone follow a task's running stage container live. */
export interface Watcher {
  follow(taskId: string, label: string, cwd: string, container: string): Promise<void>;
  /** The task needs no watching anymore. */
  close(taskId: string): Promise<void>;
}

/** Runs one stage for one task. */
export type StageRunner = (context: StageContext) => Promise<StageResult>;
