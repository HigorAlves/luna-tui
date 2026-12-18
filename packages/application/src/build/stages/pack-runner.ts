// The stages that run as packs in a sandbox: the machine writes a StageInput, the container
// runs the factory runner, and the machine ingests what the pack left in /out.
import { createHash } from "node:crypto";
import { designSettings, writableHelper, type CheckSpec, type Scenario, AnswerScenario, AnswerStep, type CapturePlan, type DesignSpec, type ParityCapture, type CiContext, type ComplianceReviewContext, type CoverageSummary, type DesignContext, type DocsDriftContext, EscalationReason, type EngineId, Ledger, PACKS, Slice, ENGINES, credentialOwner, helpersOn, type CredentialOwner, resolveEngine, visionProblem, type StageInput, type PackId, type PlanContext, type QuestionsContext, type ReviewContext, type RunSummary, type ServiceSpec, type ShipContext, type TaskState, type ThreadsContext, type VideoContext, criteriaOf, scenariosOfAnswer, stepsOfAnswer, BUNDLES_DIR, GUARD_RUN_ENDED, STAGE_FILE } from "@hardness/contracts";
import { existsSync, statSync } from "node:fs";
import { z } from "zod";
import { mkdir, readFile, rm } from "node:fs/promises";
import { join, relative } from "node:path";

import { writerSlices } from "@hardness/domain/build";
import { baseShaEnv, checkEnv } from "@hardness/domain/verify";
import { ALIVE_EVERY_MS } from "@hardness/domain/build";
import type { NoProgressStop } from "@hardness/domain/build";
import { resumeLedger } from "@hardness/domain/build";
import { cardOf } from "@hardness/domain/shared";
import { isUiSlice } from "@hardness/domain/build";
import type { DesignBudget } from "@hardness/domain/e2e";
import { designRefOf } from "@hardness/domain/e2e";
import { webRoots } from "@application/e2e/stages/e2e.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import type { StageOutcome } from "@hardness/domain/tasks";
import { cardBaseOf } from "@application/shared/card-base.ts";
import { type GitPort, type Workspace } from "@application/shared/ports/git.ts";
import type { FsPort } from "@application/shared/ports/fs.ts";
import type { ProcessPort } from "@application/shared/ports/process.ts";
import { CredentialWaitError, type CredentialMount, type Credentials, NoCredentialError } from "@application/shared/ports/credentials.ts";
import { GUARD_ANSWERS_MOUNT, type GuardEntry, type RunGuardJudge, type GuardJournal, type GuardSpec, type SandboxPort, type SandboxResult, type SandboxRun, SecretsMissingError } from "@application/shared/ports/sandbox.ts";
import { type EgressPolicy, blockedPayloads } from "@application/sandbox/egress-policy.ts";
import type { InstallInput, InstallOutcome } from "@application/sandbox/install.ts";
import type { SecretStore } from "@application/projects/secrets.ts";
import { redactDeep, secretRedactor } from "@hardness/domain/shared";
import { egressKindOf } from "@hardness/domain/build";
import { saveKept } from "@application/sandbox/kept-sandboxes.ts";
import { LOCKFILES, envOf } from "@hardness/domain/shared";
import { safe } from "@hardness/domain/shared";
import { type HostCapacity, type SandboxBounds, DEFAULT_GUARD_BOUNDS, fitToHost, guardOf, sandboxSizeOf, stageGuardPolicy } from "@hardness/domain/shared";
import { writingSizeOf } from "@hardness/domain/build";
import type { RunSlots } from "../run-slots.ts";
import { SLOT_LEASE_MS, slotMailbox } from "./run-slot-mailbox.ts";
import { safetyReleasedOf, type Trust, trustOf, untrustedNote, untrustedOriginOf } from "@hardness/domain/shared";
import { envBrokenDetail, toolchainDetail, type ToolchainStop } from "@application/verify/env-broken.ts";
import { type DetectedChecks } from "@hardness/domain/build";
import { detectChecksOnDisk } from "@application/shared/detect-disk.ts";
import { onLatestDefault } from "@application/shared/latest-default.ts";
import { PROTECTED_BRANCHES, branchLinkOf } from "@hardness/domain/jira";
import { lockedFilesRemoved, lockedFilesTouched } from "@hardness/domain/shared";
import { type ScopeIssue, scopeIssues } from "@hardness/domain/build";
import { diffSummaryOf } from "@hardness/domain/build";
import { StuckDetector } from "@hardness/domain/pipeline";
import { type ExecResult } from "@application/shared/ports/process.ts";
import { checkpointPush } from "@application/pipeline/stages/checkpoint.ts";
import { readScenarioReds } from "./scenario-reds.ts";

import type { TruthSink } from "@application/agents/decision-truth.ts";
import { bridgeGuard } from "@application/sandbox/bridge-guard.ts";
import { type McpCallRow, bridgeFor, cappedRow, DESIGN_MOUNT, mcpAnswers } from "@application/e2e/stages/design-bridge.ts";
import type { Mcp } from "@application/agents/mcp.ts";
import { type HelperRuns, type HelperRunsDeps, type HelperEscalation, helperRuns } from "./helper-runs.ts";
import { type Decide, buildChecks, buildWatch, cardSearchAnswers, loopAnswers } from "./build-watch.ts";
import { type CardHit, sourceKindOf } from "@hardness/domain/tasks";
import { ingestStageOutput, toStageResult } from "@application/pipeline/stages/ingest.ts";
import { prepareStageCredentials } from "./stage-credentials.ts";
import { PACK_LIMITS, approvedScenarios, buildStageInput, limitsFor, workOf } from "@hardness/domain/pipeline";
import { everApproved } from "@hardness/domain/planning";
import { chooseEffort, limitReviewerEngine, reviewerEngine } from "@hardness/domain/agents";
import { pickEngine } from "@application/agents/engine.ts";
import type { Economy } from "@application/economy/economy.ts";
import type { Graph } from "@application/graph/graph.ts";
import { PolicyStore } from "@application/projects/policy.ts";
import { withReproduce } from "@application/verify/reproduce-checks.ts";
import { RepoImageError } from "@application/sandbox/repo-images.ts";
import { type GraphReadiness, graphEscalation, graphSkipped } from "@application/graph/graph-ready.ts";
import type { EmittableKind, StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";

export interface AgentDeps {
  /** The id of a local image, for the environment hash; absent, no environment is recorded. */
  imageId?: (image: string) => Promise<string>;
  /** The base stage image. */
  image: string;
  /** The machine's judge for stage guards (RFC 0012), when its listener is up. It gives its port, whether a Jev credential can run its pack, and the per-run keys. When absent, no guard has a judge. */
  guardJudge?: {
    port: number;
    /** The listener is up and a Jev credential can run the pack: SafeAgents' guard may use the judge. */
    available(): Promise<boolean>;
    /** The judge exists and a Jev credential can run the pack: the factory's gate may ask it, with no listener (RFC 0012, Track C). */
    availableFor(layer: "factory"): Promise<boolean>;
    register(taskId: string, trust: Trust, runId?: string): string;
    revoke(token: string): void;
    /** One run's entry for the factory's guard requests. The run's count is shared with its SafeAgents key. */
    openRun(runId: string, taskId: string, trust: Trust): RunGuardJudge;
  };
  /** The machine's own stage guard image (`RUNNER_GUARD_IMAGE`). Absent, no run is guarded (tests). */
  guardImage?: string;
  /** Resolves the image a repository's stages run in (its own, built from its base, or `image`); absent, every repository runs in `image`. */
  repoImages?: {
    ensure(repoPath: string, signal?: AbortSignal, taskId?: string): Promise<{ image: string }>;
    /** What the image lacks of the project's `toolchains`; a stop line ends the stage before an agent runs. */
    toolchainCheck?(repoPath: string, signal?: AbortSignal): Promise<ToolchainStop>;
  };
  /** The image with browsers, used by the e2e pack. */
  qaImage: string;
  /** The image with the video tools, used by the recording pack; absent falls back to the QA image. */
  videoImage?: string;
  /** Each engine's credential; a stage gets only its own engine's. */
  credentials: Credentials;
  worktreesDir: string;
  stateDir: string;
  /** A client of the machine's MCP servers for one run (RFC 0013): each stage gets its own, closed when it ends. Absent, no stage is given a bridged tool. */
  mcpFor?: () => Mcp;
  /** `allow` gives an untrusted card's stage bridged tools too (`untrusted: allow` in mcp.yaml); the default refuses. */
  mcpUntrusted?: "allow" | "deny";
  /** The designer agents' budget, a card's "design off" and the shas the machine picked for the card on earlier runs (RFC 0013); read at call time, bound late. Absent, no budget applies. */
  design?: { budget?: (taskId: string) => Promise<DesignBudget>; cardOff?: (taskId: string) => Promise<boolean>; picked?: (taskId: string) => Promise<string[]> };
  /** What is wrong with the host's git for the helper's pick (older than 2.40), or null; absent, nothing is. Delegation is unavailable while it says something. */
  gitProblem?: () => Promise<string | null>;
  /** The coordinator of the ui-designer helper (tests pass their own). */
  helperRuns?: typeof helperRuns;
  /** Runs a stage container: the docker sandbox's `runSandbox`; tests pass a fake. */
  sandbox: (run: SandboxRun) => Promise<SandboxResult>;
  /** The host's git: the card's workspace, its commits and the helper's picks. */
  git: GitPort;
  /** The host's files: a regular-file read and the redaction of a run's output. */
  fs: Pick<FsPort, "readRegularFile" | "redactFiles">;
  /** The host's processes: the locked-test replay's command, when `exec` is not given. */
  process: Pick<ProcessPort, "exec">;
  /** The sandbox's naming: a repo's cache volume. */
  sandboxPort: Pick<SandboxPort, "cacheVolumeFor" | "readGuardJournal" | "readGuardCalls">;
  /** The list of hosts each run may reach; absent (`MACHINE_EGRESS=off`, tests) a run joins an ordinary bridge as before the allow-list. */
  egress?: EgressPolicy;
  /** Installs the card's dependencies from its lockfile before a writable stage (packages/application/src/sandbox/install.ts); absent, nothing is installed by the machine. */
  install?: (input: InstallInput) => Promise<InstallOutcome>;
  /** The owner's store of a repository's scoped secrets; only the browser runs read it, for their QA target's credential. */
  secrets?: SecretStore;
  /** Finds the project's own check commands; the locked-test replay runs the test one. */
  detect?: (worktreePath: string) => Promise<DetectedChecks>;
  /** Each repo's luna.yaml; one store is shared so a bad edit warns once. */
  policies?: PolicyStore;
  /** What the Docker host has (read once at boot); absent or null, no size is compared with it. */
  hostCapacity?: () => HostCapacity | null;
  /** The run slots (RFC 0014): the host's lease keeper, how long a container's lease may last, and how a container this machine started is resized. Absent, no run asks for a slot and no container is resized. */
  runSlots?: { keeper: RunSlots; limitMs?: number; resize: (container: string, size: { cpu: number; memoryGb: number }) => Promise<{ ok: boolean; reason?: string }> };
  /** The credentials whose usage window is latched now (the pipeline's): the reviewer then runs on the working family. Absent, none is. */
  latched?: () => CredentialOwner[];
  /** The task's record (last implementing ledger, every run): implementing resumes its ledger from it, the retro reads it. */
  history?: (taskId: string) => Promise<{ ledger: Ledger | null; runs: RunSummary[] }>;
  /** The machine's code graphs: a repo's current one is mounted read-only at /graph in every stage. */
  graph?: Graph;
  /** The token economy: what each run starts with (the loop guard's envelope), folded again when it ends (the pipeline does that). Absent, a run gets none. */
  economy?: Economy;
  /** Asked for when a repo has no graph yet, so the first build starts without a stage waiting on it. */
  ensureGraph?: (repoPath: string) => void;
  /** Waits for the repository's code graph before triage reads it (see plan.ts); absent, triage never waits. */
  graphReady?: (input: { repoPath: string; signal: AbortSignal; skip: boolean; note?: (text: string) => Promise<void> }) => Promise<GraphReadiness>;
  /** What a stacked card's workspace is cut from, asked once when the workspace is first made (built from the dependency rule over the rows as they are now): the parent's branch, "merged" (cut from the default branch and drop the card's base), "gone" (the run fails with the reason), or null for a card with no base. */
  baseFor?: (task: TaskRow) => Promise<{ state: "open"; branch: string } | { state: "merged" } | { state: "gone"; reason: string } | null>;
  /** Drops a card's `card.base` (the pipeline's `clearBase`). */
  clearBase?: (taskId: string) => Promise<void>;
  /** Runs a host command; the locked-test replay uses it for the project's test command. */
  exec?: (
    command: string,
    args: string[],
    options: { env?: NodeJS.ProcessEnv; cwd?: string; signal?: AbortSignal; timeoutMs?: number; services?: Record<string, ServiceSpec>; repoPath?: string },
  ) => Promise<ExecResult>;
  /** Runs a command on the host (not in the stage image): the build watch pushes the task branch with it. */
  hostExec?: (command: string, args: string[], options?: { cwd?: string; signal?: AbortSignal; timeoutMs?: number }) => Promise<ExecResult>;
  /** Runs a decision pack on a check context (red_check, scope_check) for the build watch; null runs Build without the checks. Read at call time: main.ts binds it late. */
  decide?: Decide | null;
  /** Told what the stages learn about a decision after the fact (RFC 0005 wave 7); absent keeps nothing. */
  truth?: TruthSink | null;
  /** How often the build watch looks at the run's ledger, in ms. */
  watchEvery?: number;
  /** The monotonic clock (ms) the no-progress stop counts on; `workingNow` when absent (tests). */
  progressClock?: () => number;
  /** Replaces the git reads the scope check makes (tests). */
  scopeGit?: { nameStatus(from: string, to: string): Promise<string>; diff(from: string, to: string): Promise<string> };
  /** Replaces the wait between checkpoint push tries (tests). */
  pushSleep?: (ms: number) => Promise<void>;
  /** The board search triage's agent asks for (`card_search`): read-only, the task's own repository only. Absent: the tool answers nothing. */
  cards?: { search(request: { repoPath: string | null; selfId: string; selfSource: string | null; query: string }): Promise<CardHit[]> };
}

/** Every branch the pipeline writes starts with this; see `workspaceFor`. */
const TASK_BRANCH_PREFIX = "task/";

/** How long the original tests may take when replayed against a changed test file. */
const LOCKED_REPLAY_TIMEOUT_MS = 10 * 60_000;

const MINUTE = 60_000;
/** Where a repo's graph is mounted in a stage container, and the file the `graphify` verbs read. */
const GRAPH_MOUNT = "/graph";
const GRAPH_FILE = "/graph/graphify-out/graph.json";
const isFile = (path: string): boolean => {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
};

/** The branch the machine gives a helper's workspace (`helperBranch` in packages/adapters/src/git/helper.ts). */
const HELPER_BRANCH = /^luna-helper-\d{1,6}$/;

/** The packs that drive the QA target in the browser (RFC 0013): they run in the QA image, hold the one target's credential and may reach its hosts. */
const BROWSER_PACKS: ReadonlySet<PackId> = new Set<PackId>(["e2e", "a11y_audit"]);

export interface AgentExtra {
  /** A retry of a run that ended on its turn cap (RFC 0014): how many steps more of limits it gets. Set by `runAgent` itself. */
  limitsBump?: number;
  /** ui_design (RFC 0013, phase 5): the helper's own workspace, made by the machine at the card's tip. Used instead of the task's; never persisted to it. A read-only pack (a review pass) may take one too, and so may one of Build's parallel writers (`writer`); any other writable pack is refused one. */
  workspace?: { path: string; branch: string };
  /** ui_design: the slice it builds, the implementer's message, the base it starts from and the files each side owns. */
  helper?: StageInput["context"]["helper"];
  /** implementing: this run is one of Build's parallel writers (RFC 0014): the plan's steps it builds, the files it may not touch and the ledger it starts from. Only with a `workspace` of its own. */
  writer?: { steps: number[]; locked: string[]; ledger: Ledger };
  /** ci_watch: what the host fetched about the PR's CI, since the sandbox has no GitHub credential. */
  ci?: CiContext | null;
  /** reviewing: the PR's diff, files and comments, fetched by the host. */
  review?: ReviewContext | null;
  /** compliance_review: the repo's regimes and its wiki's control pages, read by the host; the diff is `review`, or the worktree's. */
  compliance?: ComplianceReviewContext;
  /** docs_drift: the repo, the change's files and the repo's doc files; the worktree is the change. */
  docsDrift?: DocsDriftContext;
  /** addressing: the PR's unresolved threads, fetched by the host. */
  threads?: ThreadsContext | null;
  /** reviewing_memory: the last implementing ledger and every earlier run, from the machine's records. */
  history?: { ledger: Ledger | null; runs: RunSummary[] } | null;
  /** setup: run over the repo checkout itself, read-only, no task worktree or branch. */
  checkout?: boolean;
  /** false: the machine installs nothing before this writable run (a merge round whose conflict markers sit in a manifest or lockfile the install reads). */
  install?: false;
  /** The plan stage's packs: the plan under review (the test designer reads it as its plan; a second round carries the gaps or the review). */
  plan?: PlanContext;
  /** design_spec: the card's design reference, composed by the machine. */
  design?: DesignContext;
  /** a11y_audit: the WCAG level the repo asks for; absent, AA. */
  a11yLevel?: "AA" | "AAA";
  /** verifying, when luna.yaml declares no checks: the checks the machine detected and will run (FV-008). */
  detectedChecks?: CheckSpec[];
  /** build_tests: the scenario ids the machine checks itself (commands, browser scenarios). */
  machineChecks?: string[];
  /** e2e: the captures the browser run is asked to take for the frames its scenarios cite (RFC 0013). */
  parityPlan?: CapturePlan;
  /** design_parity: what the browser run captured, the plan it followed and the approved spec; the captures themselves are mounted. */
  parity?: { plan: CapturePlan; captures: ParityCapture[]; spec: DesignSpec | null };
  /** question_council: the open triage questions, the card and the answers so far. */
  questions?: QuestionsContext;
  /** verifying: the files the code graph says depend on what the change touched. */
  blastRadius?: string[];
  /** verifying: the coverage of the change's added lines. */
  coverage?: CoverageSummary;
  /** verifying: the image the stage chose once (it compared the environment against it); the sandbox runs in it and the repository's image is not resolved again. */
  image?: string;
  /** The video packs: the scenarios, target, narration and measurements. */
  video?: VideoContext | null;
  /** verifying after a shipped PR's fix: the commit to diff against, over the branch's fork point (only the delta is reviewed). */
  baseCommit?: string;
  /** verifying in a fix round on a shipped PR: the fix's base and what the review asked (`context.fixDelta`). */
  fixDelta?: { base: string; request: string };
  /** pr_reply: the thread and the pack, built by the host; a reviewer's text only ever rides here. */
  ship?: ShipContext;
  /** reviewing_memory: the learned facts the retro may promote. */
  factCandidates?: Array<{ id: string; text: string }>;
  /** implementing: every path of the tests commit, protected from change. */
  testsFiles?: string[];
  /** implementing: the source files that hold Rust's inline tests, which the implementer may change. */
  inlineTests?: string[];
  /** implementing, feature route: the commit the scope is measured from (the tests commit the machine made); absent, the branch's base. */
  scopeBase?: string;
  /** implementing: the tests Build's tests step made, one per scenario. */
  scenarioTests?: { scenario: string; file: string }[];
  /** build_tests: the scenarios the machine asks no test for (command checks, browser scenarios): the writer is not shown them. */
  noTestScenarios?: string[];
  /** implementing, after a failed regression sweep: the failing checks and their output tails. */
  sweepFailures?: { name: string; tail: string; own?: string[]; base?: string }[];
  /** implementing: the checks of a CI finding's reproduce command (`reproduceChecksOf`), listed with the repository's own checks. */
  reproduceChecks?: CheckSpec[];
  /** Extra mounts for the container, after the worktree's own (the critic's /evidence, read-only). */
  mounts?: CredentialMount[];
  /** e2e: the one target the browser run is given, chosen by the machine (the app it started, a preview); absent, the repository's first declared QA target, or none. Only its credential is loaded. */
  qaTarget?: { name: string; baseUrl: string; credential?: string | null; reentrant?: boolean } | null;
  /** e2e: more networks the run joins (the app's), and the names it reaches directly instead of through its proxy. */
  alsoJoin?: string[];
  noProxy?: string[];
  /** e2e: secret values of the app, the seed or the deploy, which the browser run never holds: used only to clean what its output and files carry. */
  redactValues?: Record<string, string>;
}

/** `host:port` of each QA target's URL, for the browser run's list (an address or a private name is dropped later, by the list's own rules). */
export function targetHosts(targets: ReadonlyArray<{ baseUrl: string }>): string[] {
  return targets.flatMap((target) => {
    try {
      const url = new URL(target.baseUrl);
      return [`${url.hostname}:${url.port || (url.protocol === "https:" ? "443" : "80")}`];
    } catch {
      return [];
    }
  });
}

/** The files the plan's slices touch, with the code map's files to change or test when it has one (a file only to read is not planned). */
function plannedFiles(plan: StageInput["plan"]): string[] {
  const touched = (plan?.slices ?? []).flatMap((slice) => {
    const parsed = Slice.safeParse(slice);
    return parsed.success ? parsed.data.touchpoints : [];
  });
  return [...new Set([...touched, ...(plan?.map?.files ?? []).filter((f) => f.role !== "read").map((f) => f.path)])];
}

const SCOPE_TITLES: Record<ScopeIssue["kind"], string> = {
  undeclared_file: "file outside the plan, not declared",
  locked_file: "file another agent holds",
  test_removed: "test removed",
  switched_off_test: "test or check switched off in place",
  test_weakened: "scenario test changed after the tests commit",
  test_adjusted: "scenario test edited without changing an assertion",
  secret: "secret-looking addition",
  new_dependency: "dependency the plan did not name",
  unrelated_refactor: "unrelated refactor",
  todo: "TODO left in place",
};
const SCOPE_ADVICE: Partial<Record<ScopeIssue["kind"], string>> = {
  undeclared_file: "The plan's slices and the code map do not name this file and the answer did not declare it. Revert it, or declare it in outOfMap with the reason the slice needs it.",
  locked_file: "Another agent holds this file for its slice. Revert your change to it; the machine puts the other agent's work on the branch.",
  test_removed: "The change removes this test; restore it.",
  switched_off_test: "A test or a check was switched off in place (skip, only, ignore, disabled; a lint or format rule turned off or a path ignored in its config). Turn it back on and fix the code instead.",
  test_weakened: "A scenario's tagged test was changed or dropped after the tests commit. Restore it and make it pass.",
  secret: "The change adds something that looks like a secret. Remove it.",
};

const OutOfMap = z.array(z.object({ path: z.string(), reason: z.string() }));

/** The packs whose run, ended on its turn cap, is run once more with the next step of its limits before it fails: one under-estimate is not a gate. */
// Triage too: a turn cap there escalated the card, and the machine's automatic answer then ran the same failing run (DISCOVER-300).
const RETRY_ON_TURN_CAP: ReadonlySet<PackId> = new Set<PackId>(["plan", "verifying", "triage"]);
const TURN_CAP = /maximum number of turns|max(?:imum)? turns/i;

export async function runAgent(deps: AgentDeps, context: StageContext, pack: PackId, extra: AgentExtra = {}): Promise<StageResult> {
  const first = await runAgentOnce(deps, context, pack, extra);
  const why = typeof first.detail?.error === "string" ? first.detail.error : "";
  if (!RETRY_ON_TURN_CAP.has(pack) || extra.limitsBump || first.outcome !== "fail" || !TURN_CAP.test(why) || context.signal.aborted) return first;
  await context.note?.(`${pack} ended on its turn cap: running it once more with the next step of its limits`).catch(() => {});
  return runAgentOnce(deps, context, pack, { ...extra, limitsBump: 1 });
}

async function runAgentOnce(deps: AgentDeps, context: StageContext, pack: PackId, extra: AgentExtra = {}): Promise<StageResult> {
  // The image the stage's sandbox runs in is chosen once, inside the run, and carried out here: the record of Build's environment names it, never a second resolution.
  const chosen: { image?: string } = {};
  const ran = { container: false };
  const helper: HelperHold = {};
  const result = withHelper(await runAgentIn(deps, context, pack, extra, chosen, ran, helper), helper);
  // The container's run is folded into the economy before anything else starts in the folder: the next container of a Build overwrites its events.
  if (ran.container) await foldRun(deps, context, pack, result);
  // The environment a passing Build ran in: the run's own record, and the Build Report's `envHash`.
  const path = result.workspace?.worktreePath;
  if (pack !== "implementing" || result.outcome !== "pass" || !path || !deps.imageId) return result;
  try {
    const commit = await deps.git.headCommit(path);
    return { ...result, detail: { ...result.detail, env: envOf({ image: await deps.imageId(chosen.image ?? deps.image), lockfiles: await deps.git.lockfilesAt(path, commit, LOCKFILES), commit }) } };
  } catch (error) {
    console.warn(`could not record the Build's environment: ${(error as Error).message}`);
    return result;
  }
}

/** What the container's own result file says the run ended as, before the machine has ingested it: only a clean pass is "pass". */
async function peekOutcome(fs: Pick<FsPort, "readRegularFile">, file: string): Promise<StageOutcome> {
  try {
    const result = JSON.parse(await fs.readRegularFile(file, 4 * 1024 * 1024)) as { ok?: unknown; outcome?: unknown; answer?: { kind?: unknown } | null };
    if (result.ok === false) return "fail";
    // Runners before the `escalated` outcome reported a stop on purpose as a pass with an escalated answer; ingest reads it as escalated, so does this (a returned helper must not land on it).
    if (result.outcome === "pass" && result.answer?.kind === "escalated") return "escalated";
    return result.outcome === "pass" || result.outcome === "needs_input" || result.outcome === "test_change" || result.outcome === "escalated" ? result.outcome : "fail";
  } catch {
    return "fail";
  }
}

/** What the implementing run keeps of its helper's coordinator, for the end of the run. */
interface HelperHold {
  runs?: HelperRuns;
  /** The machine's own decision at the end of the run (set once, after the container ended). */
  escalation?: HelperEscalation | null;
}

/** The run's result with the helper's part. The helper's state goes in `detail.helper`. The machine's facts decide the escalation, whatever the agent answered (D8). `merge_conflict` and `guard_blocked` always apply; `design_budget` applies only after a pass. Without a helper, the function returns the result as it is. */
function withHelper(result: StageResult, hold: HelperHold): StageResult {
  const status = hold.runs?.status();
  const e = hold.escalation;
  if (!status && !e) return result;
  const detail = { ...result.detail, ...(status ? { helper: status } : {}) };
  if (e && (e.escalate === "merge_conflict" || e.escalate === "guard_blocked" || result.outcome === "pass")) {
    // `escalation` alone is rewritten to `other` by Build; the fact keeps the reason (decideBuildEscalation).
    return { ...result, outcome: "escalated", detail: { ...detail, escalation: e.escalate, escalationFact: e.escalate, reason: e.reason, options: [] } };
  }
  return { ...result, detail };
}

/** The containers a run folder has held in this process, for the ordinal that tells them apart. */
const containersIn = new Map<string, number>();
const CONTAINERS_KEPT = 500;

/** Folds one container run into the repository's economy: its pack, its folder's events, its tokens. Never throws. */
async function foldRun(deps: AgentDeps, context: StageContext, pack: PackId, result: StageResult): Promise<void> {
  const repoPath = context.task.repoPath;
  if (!deps.economy || !repoPath) return;
  try {
    const nth = (containersIn.get(context.runId) ?? 0) + 1;
    containersIn.delete(context.runId);
    containersIn.set(context.runId, nth);
    if (containersIn.size > CONTAINERS_KEPT) containersIn.delete(containersIn.keys().next().value!);
    const config = (await (deps.policies ?? sharedPolicies).for(repoPath)).factory.economy;
    const runtime = result.run?.info?.runtime;
    const tokens = result.usage?.tokens;
    await deps.economy.afterRun({
      repoPath,
      runId: nth === 1 ? context.runId : `${context.runId}#${nth}`,
      folder: context.runId,
      pack,
      cardId: context.task.id,
      outcome: result.rateLimited ? "rate_limited" : result.outcome,
      tokens: tokens ? { ...tokens, cached: tokens.cached ?? 0 } : null,
      ...(runtime === "claude" || runtime === "eve" || runtime === "jev" ? { runtime } : {}),
      ...(result.usage ? {} : { fold: false }),
      config,
    });
  } catch {
    // The economy never stops a stage.
  }
}

/** What the recorder's demo fixture reads (apps/machine/runner-video/tools/fixture.ts): the timeline in the read-only job folder that video.ts
 *  mounts, and the timing file in the output folder the machine reads it from. The recorder's commands cannot set a variable. */
const RECORDING_ENV = { LUNA_TIMELINE: "/video-job/timeline.json", LUNA_TIMING: "/out/files/video/timing.json" } as const;

/** Most guard events a stage logs. The rest are one `more` row. */
const GUARD_EVENTS_MAX = 20;

/** Logs one card event per guard entry, from SafeAgents' journal and the factory's own `guard.call` events. An event never carries the call's arguments or the ticket.
 *  It logs at most 20 events across both layers, then one `more`, and one note when lines were skipped or a file was cut. Returns the entries, SafeAgents' first. */
async function recordGuardEntries(context: StageContext, journals: GuardJournal[]): Promise<GuardEntry[]> {
  const entries = journals.flatMap((journal) => journal.entries);
  // Past the cap the serious entries must survive: blocked, then flagged, then suspicious, each in the order it came.
  const rank = { blocked: 0, flagged: 1, suspicious: 2 } as const;
  const kept = new Set(entries.map((entry, at) => ({ entry, at })).sort((a, b) => rank[a.entry.verdict] - rank[b.entry.verdict] || a.at - b.at).slice(0, GUARD_EVENTS_MAX).map((k) => k.at));
  const shown = entries.map((entry, at) => ({ entry, at })).filter(({ at }) => kept.has(at));
  const emit = (kind: EmittableKind, payload: Record<string, unknown>) => Promise.resolve(context.emit?.(kind, payload)).catch(() => {});
  for (const { entry } of shown) {
    await emit(`guard.${entry.verdict}`, { id: entry.id, tool: entry.tool, source: entry.source, signals: entry.signals, ...(entry.reason !== null ? { reason: entry.reason } : {}), ...(entry.judge !== undefined ? { judge: entry.judge } : {}) });
  }
  if (entries.length > GUARD_EVENTS_MAX) await emit("guard.more", { more: entries.length - GUARD_EVENTS_MAX });
  const skipped = journals.reduce((sum, journal) => sum + journal.skipped, 0);
  const truncated = journals.some((journal) => journal.truncated);
  if (skipped > 0 || truncated) await emit("guard.skipped", { skipped, truncated });
  return entries;
}


/** The guard a run asks for, or null. Pure. With no machine policy loaded, the guard is the policy's own default: `log` for both trusts. */
export function stageGuardOf(input: { pack: (typeof PACKS)[PackId]; engineRuntime: string; relayed: boolean; image: string | undefined; bounds: SandboxBounds | undefined; trust: Trust; journalDir: string }): (Omit<GuardSpec, "judge"> & { image: string }) | null {
  const { pack, bounds } = input;
  if (!input.image || !input.relayed || input.engineRuntime !== "claude" || pack.kind !== "agent") return null;
  const a = pack.access;
  if (!(a.read || a.write || a.web || a.agent || a.skills || a.commands.length > 0 || a.luna.length > 0)) return null;
  const { mode, blockSeverity } = guardOf(bounds ?? DEFAULT_GUARD_BOUNDS, input.trust);
  return mode === "off" ? null : { mode, blockSeverity, journalDir: input.journalDir, image: input.image };
}

/** The cards whose untrusted run has been said on the task, so it is said once. */
const untrustedNoted = new Set<string>();

async function runAgentIn(deps: AgentDeps, context: StageContext, pack: PackId, extra: AgentExtra = {}, chosen: { image?: string } = {}, ran: { container: boolean } = { container: false }, helperHold: HelperHold = {}): Promise<StageResult> {
  const { task } = context;
  if (!task.repoPath) {
    throw new Error("the task has no repoPath; create it with a repo to run real stages");
  }
  const limits = PACK_LIMITS[pack];
  if (extra.checkout && limits.writable) throw new Error(`${pack} is writable; a checkout run must be read-only`);
  const policy = await (deps.policies ?? sharedPolicies).for(task.repoPath);
  // What the machine's sandbox policy lowered of the repository's cpu and memory: said on the task, so the cap is never silent.
  for (const line of policy.bounds?.notes ?? []) await context.note?.(line).catch(() => {});
  // A GitHub card from outside the repository's own people: its own cache volume and the policy's runtime for it. Said once on the task.
  const trust = trustOf(task);
  const asked = sandboxSizeOf(policy, trust);
  // What the Docker host can give: a size above it is held to it (docker.ts holds every container to it again), and the event below says so.
  const { size, clamped } = fitToHost(asked, deps.hostCapacity?.() ?? null);
  if (trust === "untrusted" && !untrustedNoted.has(task.id)) {
    untrustedNoted.add(task.id);
    await context.note?.(untrustedNote({ ...size, released: safetyReleasedOf(task.source), untrustedOrigin: untrustedOriginOf(task.source) })).catch(() => {});
  }
  // The repository's own image, built from the base its luna.yaml names; a build that fails is an environment problem with the reason.
  let stageImage = extra.image ?? deps.image;
  if (deps.repoImages && !extra.checkout && !extra.image) {
    try {
      stageImage = (await deps.repoImages.ensure(task.repoPath, context.signal, task.id)).image;
    } catch (error) {
      if (!(error instanceof RepoImageError)) throw error;
      return { outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "image", reason: `the repository's image could not be built: ${error.reason}`, options: ["fix sandbox.image.base in luna.yaml, or remove it to use the machine's image, then resume"] } };
    }
  }
  // A tool the image lacks would fail the card late (Build, after ten minutes of test design); stop it here, once, with the way out.
  if (deps.repoImages?.toolchainCheck && !extra.checkout && !extra.image) {
    const check = await deps.repoImages.toolchainCheck(task.repoPath, context.signal);
    if (check.stop.length > 0) return { outcome: "escalated", detail: toolchainDetail(check) };
  }
  chosen.image = stageImage;
  if (pack === "triage" && deps.graphReady) {
    const ready = await deps.graphReady({ repoPath: task.repoPath, signal: context.signal, skip: graphSkipped(context.approvals), ...(context.note ? { note: context.note } : {}) });
    if (ready.state === "failed") return graphEscalation(ready.reason);
  }
  // The branch the pipeline would give this task today: `task/<id>-<slug>`, or the repo's
  // `jira.branch` pattern for a linked task (with the id appended when the repo already has
  // that branch). A task that already works somewhere keeps that branch: it was named and
  // checked when the worktree was made, and the link cannot change while the worktree exists,
  // so a later issue-type change in Jira does not rename what is already pushed.
  const owned = await deps.git.ownedWorkspace(task, task.repoPath, deps.worktreesDir, policy.jira?.branch);
  // The ui-designer works in a workspace of its own, made by the machine; the task's is not its own and is never written.
  const helperRun = pack === "ui_design" && extra.workspace !== undefined && extra.helper !== undefined && !extra.checkout;
  // One of Build's parallel writers works in a workspace of its own too, made by the machine at the card's tip: what it commits reaches the card only when the machine takes it.
  const writerRun = pack === "implementing" && extra.workspace !== undefined && extra.writer !== undefined && !extra.checkout;
  /** A writable run in a workspace the machine made beside the card's: never the task's folder, branch or record. */
  const own = helperRun || writerRun;
  // A read-only sub-run (a review pass) may bring a workspace of its own, made and removed by its caller: it is never the task's, so it never touches task.worktreePath, imports nothing and records no workspace on the result.
  if (extra.workspace !== undefined && !extra.checkout && !own && PACKS[pack].writable) {
    return { outcome: "fail", detail: { error: `refusing to run ${pack} in a workspace the caller made: only a read-only pack, the ui-designer helper or a parallel writer takes one` } };
  }
  const isolated = extra.workspace !== undefined && !extra.checkout && !own;
  const persisted = Boolean(task.branch && task.worktreePath) && !extra.checkout && !own && !isolated;
  const workspace: Workspace = own || isolated ? { ...extra.workspace! } : extra.checkout ? { branch: "", path: task.repoPath } : persisted ? { branch: task.branch!, path: task.worktreePath! } : owned;
  // The branch is a structural gate: whatever a task row says, a writable stage only ever
  // commits to a branch the pipeline owns: a `task/` branch, the one it named for a linked
  // task (the branch it persisted carries the issue key or the task id, never a protected
  // name), or, for a PR task, the PR's own head branch.
  const prBranch = task.source?.kind === "github_pr" ? task.source.headRef : null;
  const link = branchLinkOf(task);
  const ownsPersisted = (branch: string): boolean => persisted && link !== null && (branch.includes(link.key) || branch.includes(task.id.slice(0, 8)));
  const protectedBranch = limits.writable && !extra.checkout && (PROTECTED_BRANCHES.has(workspace.branch) || workspace.branch === (await deps.git.defaultBranch(task.repoPath)));
  if (
    limits.writable &&
    (protectedBranch || (!own && !workspace.branch.startsWith(TASK_BRANCH_PREFIX) && workspace.branch !== prBranch && workspace.branch !== owned.branch && !ownsPersisted(workspace.branch)) || (own && !HELPER_BRANCH.test(workspace.branch)))
  ) {
    return {
      outcome: "fail",
      detail: { error: `refusing to run ${pack} on branch ${workspace.branch}: the pipeline only writes ${TASK_BRANCH_PREFIX}* branches (or the branch it named for a Jira-linked task)` },
    };
  }
  // A folder that is neither a card's workspace nor a linked worktree of the repository (its own main checkout) is nobody's to run in.
  if (!extra.checkout && persisted && !deps.git.isClone(workspace.path) && !isFile(join(workspace.path, ".git")) && existsSync(workspace.path)) {
    return { outcome: "fail", detail: { error: `refusing to run ${pack} in ${workspace.path}: it is not a card's workspace` } };
  }
  // A card still on a linked worktree moves to a workspace of its own before its next run: branch and commits kept, uncommitted work carried over.
  if (!extra.checkout && persisted && !deps.git.isClone(workspace.path)) await deps.git.moveToClone(task.repoPath, workspace);
  let stackedOn: { branch: string } | undefined;
  if (!extra.checkout && !own && !isolated && deps.baseFor && !deps.git.isClone(workspace.path)) {
    const answer = await deps.baseFor(task);
    if (answer?.state === "gone") return { outcome: "fail", detail: { error: answer.reason } };
    if (answer?.state === "open") stackedOn = { branch: answer.branch };
    else if (answer?.state === "merged") await deps.clearBase?.(task.id);
  }
  if (!extra.checkout && !own && !isolated) {
    try {
      await deps.git.ensureClone(task.repoPath, workspace, stackedOn);
    } catch (error) {
      // A parent branch that is not on origin, or a tip that is no commit: the card waits for a person with the reason; no workspace is left.
      if (!stackedOn) throw error;
      return { outcome: "fail", detail: { error: `the card could not be started on its parent's branch ${stackedOn.branch}: ${(error as Error).message.slice(0, 300)}` } };
    }
  }
  // After a restart, the container the last machine started may still be running: its name and
  // the commit it started from come from the run row, and the sandbox waits on it instead.
  const resume = context.resume;
  // Every writable run of a card starts from the latest default branch, so a person never sees in the card changes it did not make (DISCOVER-299
  // and DISCOVER-300 ran on a develop from before a fix their tests needed). A card with no commits of its own is fast-forwarded; one with commits
  // has them replayed, clean only. Uncommitted work or a conflict leaves it where it is and says why. A stacked card follows its parent instead.
  if ((pack === "implementing" || pack === "build_tests" || pack === "verifying") && limits.writable && !extra.checkout && !own && !isolated && !resume && !stackedOn && task.repoPath && deps.git.probeBaseConflict) {
    const repoPath = task.repoPath;
    const stacked = (await deps.git.stackOf(workspace.path).catch(() => ({ sha: "unknown" }))).sha;
    if (!stacked) {
      const run = (command: string, args: string[], options?: Parameters<ProcessPort["exec"]>[2]) => deps.process.exec(command, args, options);
      const probe = deps.git.probeBaseConflict.bind(deps.git);
      const latest = await onLatestDefault(
        { hasTestsCommit: Boolean(context.testsCommit) },
        {
          probe: () => probe(run, workspace.path, repoPath),
          holds: async (tip) => {
            const head = await deps.git.headCommit(workspace.path);
            return head === tip || deps.git.isAncestor(workspace.path, tip, head);
          },
          dirty: async () => (await deps.git.dirtyFiles(workspace.path)).length > 0,
          head: () => deps.git.headCommit(workspace.path),
          rebase: () => deps.git.rebaseOntoDefault(run, workspace.path, repoPath, undefined, { mergeFallback: false }),
          firstAfter: async (base) => (await deps.git.commitFiles(workspace.path, base, "HEAD"))[0]?.sha ?? null,
        },
      );
      if (latest && "moved" in latest) {
        // The rest of this stage counts the card's changes from the new base; later stages read it from the event (Pipeline.firstInputCommitOf).
        const { from, to, base, testsCommit } = latest.moved;
        context.firstInputCommit = base;
        const testsFrom = context.testsCommit;
        if (context.testsCommit && testsCommit) context.testsCommit = testsCommit;
        // The branch decides after the move too: the card's start is its tests commit's parent, never a stale record (DISCOVER-300).
        const anchor = context.testsCommit ? await deps.git.cardAnchor?.(workspace.path, task.id.slice(0, 8), context.testsCommit).catch(() => null) : null;
        if (anchor) [context.testsCommit, context.firstInputCommit] = [anchor.testsCommit, anchor.start];
        // The rename of the tests commit is logged: a finish row of this run may still name the old sha, and the next run reads it (DISCOVER-301).
        await Promise.resolve(context.emit?.("card.on_latest_default", { from, to, base, ...(testsFrom && testsCommit ? { testsFrom, testsCommit } : {}) })).catch(() => {});
        await context.note?.(`the card moved to the latest default branch: ${from.slice(0, 8)} → ${to.slice(0, 8)}`).catch(() => {});
      } else if (latest) {
        await Promise.resolve(context.emit?.("card.base_stays", { why: latest.stays })).catch(() => {});
        await context.note?.(`the card stays on its base: ${latest.stays}`).catch(() => {});
      }
    }
  }
  const inputCommit = resume?.inputCommit ?? (await (extra.checkout ? deps.git.repoHead(workspace.path) : deps.git.headCommit(workspace.path)));
  // A card's workspace is a folder: its repository is the machine's and is never mounted. Only a checkout run reads the user's
  // repository directly, through its git dir, read-only.
  const gitDir = extra.checkout ? await deps.git.commonGitDir(task.repoPath) : null;
  // A pack the state is not named for (the planner in test_design) names its container after itself.
  const unit = pack === context.stage ? context.stage : pack;
  // Runs in a workspace of their own run beside each other on the same pack and attempt (the shards of a big review): their run id tells
  // their containers apart, or Docker refuses every one but the first by name.
  const apart = isolated || writerRun ? `-${createHash("sha256").update(context.runId).digest("hex").slice(0, 6)}` : "";
  const container = resume?.container ?? `hardness-${task.id.slice(0, 8)}-${unit.replaceAll("_", "-")}-${context.attempt}${apart}`;
  const runDir = join(deps.stateDir, "runs", context.runId);
  // The task's own engine for the pack, else luna.yaml's, else the default; a re-attached run
  // keeps the engine its container started on, and a fallback after a usage limit runs the engine
  // the machine handed it (which logs why). An engine passed over is logged with why.
  // The ui-designer runs on the implementer's engine when the pack allows it, else on its own default (the implementer may be on a login only one run can hold).
  const helperEngine: EngineId | null = helperRun ? (context.engine && PACKS.ui_design.engines.allowed.includes(context.engine) ? context.engine : PACKS.ui_design.engines.default) : null;
  // What the review's risk read suggests stands only where neither the task nor luna.yaml names an engine for the pack.
  const suggestedEngines = context.suggested?.engine && !task.stages?.[pack] && !policy.engines?.[pack] ? { ...policy.engines, [pack]: context.suggested.engine } : policy.engines;
  let choice: { engine: EngineId; reason: string | null; note?: string } = resume?.engine
    ? { engine: resume.engine, reason: null }
    : helperEngine
      ? { engine: helperEngine, reason: null }
      : context.engine
      ? { engine: context.engine, reason: null }
      : await pickEngine(deps.credentials, PACKS[pack], task.stages ?? null, suggestedEngines, task.repoPath);
  // The reviewer is another model family than the implementer when that family's credential is on the machine and nobody named an engine for it.
  if (pack === "verifying" && !resume?.engine && !context.engine && "source" in choice && choice.source === "default") {
    const configured = task.stages?.implementing ?? policy.engines?.implementing ?? PACKS.implementing.engines.default;
    // A usage-limit swap may have put the implementer on the other family: the family is measured from the engine that really ran.
    const ranOn = deps.history ? (await deps.history(task.id)).runs.findLast((r) => r.stage === "implementing" && r.outcome === "pass")?.engine : null;
    const implementer = ranOn && ranOn in ENGINES ? (ranOn as EngineId) : configured;
    const ready = new Set<EngineId>();
    for (const engine of PACKS.verifying.engines.allowed) if ((await deps.credentials.check(engine, { repo: task.repoPath })).available) ready.add(engine);
    const other = reviewerEngine(PACKS.verifying, implementer, (e) => ready.has(e));
    const atLimit = new Set(deps.latched?.() ?? []);
    if (other && atLimit.has(credentialOwner(other.engine))) {
      const working = limitReviewerEngine(PACKS.verifying, implementer, (e) => ready.has(e) && !atLimit.has(credentialOwner(e)));
      if (working) choice = { engine: working.engine, reason: working.reason, note: working.reason };
    } else if (other) choice = { engine: other.engine, reason: other.reason };
  }
  // A resumed or handed engine is not re-chosen: a pack that reads images is still never started on a model that cannot (RFC 0013).
  const blind = visionProblem(PACKS[pack], choice.engine);
  if (blind) throw new Error(`${blind}: refused before the container started`);
  // The repo's effort for the pack, when the engine that runs can serve it; else the pack's own, with why.
  // The ui-designer takes the effort the repo asks for the implementer (a helper has no entry of its own: `effortsProblem` refuses one).
  const effortConfig = helperRun && policy.effort?.implementing ? { ...policy.effort, ui_design: policy.effort.implementing } : policy.effort;
  const suggestedEffort = context.suggested?.effort && !effortConfig?.[pack] ? { ...effortConfig, [pack]: context.suggested.effort } : effortConfig;
  const effortChoice = chooseEffort({ pack: PACKS[pack], engine: choice.engine, config: suggestedEffort });
  const engineEvents: { at: string; kind: string; payload: Record<string, unknown> }[] = [
    ...(choice.reason ? [{ at: new Date().toISOString(), kind: "engine", payload: { pack, engine: choice.engine, reason: choice.reason } }] : []),
    ...(effortChoice.reason ? [{ at: new Date().toISOString(), kind: "engine", payload: { pack, engine: choice.engine, reason: effortChoice.reason } }] : []),
  ];
  if (!resume) await context.started?.({ container, inputCommit, engine: choice.engine });
  // A council member's or the question council's container is no stage's (its `started` is withheld), but a restart must still find it.
  if (!resume && (pack === "council_security" || pack === "council_second" || pack === "question_council" || writerRun)) await context.subStarted?.({ container });
  // An engine asked for that gave way to the default is said on the task as it starts, not only in the run's events.
  if (choice.note) await context.note?.(choice.note).catch(() => {});

  // The repo's code graph, read-only at /graph, with how current it is against where this task forked.
  // Measured from the card's start, as the sweep and Verify's checks are: the branch's fork point alone read the default branch's own commits as the card's change.
  const baseCommit = extra.baseCommit ?? (extra.checkout ? await deps.git.repoHead(workspace.path) : await cardBaseOf(deps.git, workspace.path, task.repoPath, context.firstInputCommit));
  const graphStamp = deps.graph && policy.graph ? await deps.graph.stampOf(task.repoPath) : null;
  const graphDir = graphStamp ? deps.graph!.currentDir(task.repoPath) : null;
  if (deps.graph && policy.graph && !graphDir) deps.ensureGraph?.(task.repoPath);
  const graphContext =
    graphStamp && graphDir
      ? { path: GRAPH_FILE, commit: graphStamp.commit, builtAt: graphStamp.builtAt, fresh: baseCommit ? await deps.graph!.isFresh(task.repoPath, graphStamp, baseCommit) : true }
      : null;

  // The browser run drives ONE target, chosen here, and holds only that target's credential.
  const e2eTarget = BROWSER_PACKS.has(pack) ? (extra.qaTarget !== undefined ? extra.qaTarget : (policy.qaTargets[0] ?? null)) : null;
  // Verify is told which files the machine's own tests commit added, so a "which files change" criterion is judged without them.
  const testsRead = pack === "verifying" && context.testsCommit ? await deps.git.readCommitDiff(workspace.path, context.testsCommit).catch(() => null) : null;
  const testsCommit = testsRead
    ? { sha: context.testsCommit!, files: testsRead.nameStatus.split("\n").map((l) => l.split("\t")).filter(([status = ""]) => /^[AMCR]/.test(status)).map((cols) => cols[cols.length - 1] ?? "").filter(Boolean) }
    : null;
  // What the economy hands this run; a run with no repository, or an economy that fails, starts without it.
  const economyInput = task.repoPath ? await deps.economy?.inputFor(task.repoPath, pack, policy.factory.economy, context.runId).catch(() => undefined) : undefined;
  const history = extra.history ?? (((pack === "implementing" && !writerRun) || pack === "reviewing_memory") && deps.history ? await deps.history(task.id) : null);
  // Run slots (RFC 0014): the packs with a build watch ask the machine before a command that tests, builds or installs; the container starts at the writing size when the repository sets one.
  const slotted = deps.runSlots !== undefined && (pack === "implementing" || pack === "build_tests") && !helperRun && !extra.checkout && limits.writable;
  const writingSize = slotted ? writingSizeOf(size, policy.factory.sandbox.writing) : null;
  // Plan runs the designers without detected checks, so the runner detects them: the designer would otherwise search the worktree by hand.
  const designerChecks = (pack === "test_design" || pack === "test_design_fast") && !policy.checks?.length ? await detectedAsChecks(deps, workspace.path) : undefined;
  const input = buildStageInput({
    task: { ...task, branch: workspace.branch },
    stage: context.stage,
    pack,
    ...(extra.plan ? { plan: extra.plan } : {}),
    ...(extra.questions ? { questions: extra.questions } : {}),
    ...(extra.design ? { design: extra.design } : {}),
    ...(helperRun ? { helper: extra.helper! } : {}),
    ...(extra.a11yLevel ? { a11yLevel: extra.a11yLevel } : {}),
    ...(extra.machineChecks?.length ? { machineChecks: extra.machineChecks } : {}),
    ...(extra.parityPlan ? { parityPlan: extra.parityPlan } : {}),
    ...(extra.parity ? { parity: extra.parity } : {}),
    engine: choice.engine,
    ...(effortChoice.source === "config" ? { effort: effortChoice.effort } : {}),
    ...(policy.limits ? { limitsConfig: policy.limits } : {}),
    attempt: context.attempt,
    approvals: context.approvals,
    priorFindings: pack === "implementing" ? (context.priorFindings ?? []) : [],
    baseCommit,
    ...(extra.fixDelta ? { fixDelta: extra.fixDelta } : {}),
    ...(testsCommit ? { testsCommit } : {}),
    ...(context.unlockedTests?.length ? { unlockedTests: context.unlockedTests } : {}),
    ...(context.grantedCommands?.length ? { grantedCommands: context.grantedCommands } : {}),
    ...(context.dependencyChanges?.length ? { dependencyChanges: context.dependencyChanges } : {}),
    ...(context.triageMissing?.length ? { triageMissing: context.triageMissing } : {}),
    graph: graphContext,
    ci: extra.ci ?? null,
    review: extra.review ?? null,
    ...(extra.compliance ? { compliance: extra.compliance } : {}),
    ...(extra.docsDrift ? { docsDrift: extra.docsDrift } : {}),
    threads: extra.threads ?? null,
    ...(extra.ship ? { ship: extra.ship } : {}),
    ...(extra.blastRadius?.length ? { blastRadius: extra.blastRadius } : {}),
    ...(extra.coverage ? { coverage: extra.coverage } : {}),
    holdoutCases: policy.holdoutCases,
    ...(context.budgetMinutes !== undefined ? { budgetMinutes: context.budgetMinutes } : {}),
    ...(extra.limitsBump ? { limitsBump: extra.limitsBump } : {}),
    ...(extra.scenarioTests?.length ? { scenarioTests: extra.scenarioTests } : {}),
    ...(extra.noTestScenarios?.length ? { noTestScenarios: extra.noTestScenarios } : {}),
    ...(extra.sweepFailures?.length ? { sweepFailures: extra.sweepFailures } : {}),
    // The recorder drives the one target the film is recorded against; the e2e pack picks from the repo's list.
    qaTargets: pack === "recording" ? (extra.video?.target ? [extra.video.target] : []) : BROWSER_PACKS.has(pack) ? (e2eTarget ? [e2eTarget] : []) : policy.qaTargets,
    ...(extra.video ? { video: extra.video } : {}),
    checks: pack === "implementing" && extra.reproduceChecks?.length ? withReproduce(policy.checks, extra.reproduceChecks) : pack === "verifying" && !policy.checks?.length && extra.detectedChecks?.length ? extra.detectedChecks : designerChecks ?? policy.checks,
    ...(economyInput ? { economy: economyInput } : {}),
    ...(slotted ? { runSlots: true } : {}),
    ...(extra.factCandidates?.length ? { factCandidates: extra.factCandidates } : {}),
    history,
  });
  // A Build run starts from a ledger the machine builds from the plan: on a resume from the card's earlier ledger (committed slices kept by title while their
  // commit is on the branch, ids renumbered for the plan), on the first run from the plan alone (every slice pending). The agent never seeds it by hand from
  // `git log` (a run found it empty or numbered for an older plan). The factory loads `context.ledger`, so `slice_init` then answers that the ledger exists.
  if (pack === "implementing" && !extra.checkout && (input.plan?.slices?.length ?? 0) > 0) {
    const kept = new Set<string>();
    for (const row of history?.ledger?.slices ?? []) if (row.status === "committed" && row.commit && (await deps.git.isAncestor(workspace.path, row.commit, inputCommit).catch(() => false))) kept.add(row.commit);
    const rebuilt = resumeLedger({ planned: (input.plan?.slices ?? []).flatMap((s) => (Slice.safeParse(s).success ? [Slice.parse(s)] : [])), previous: history?.ledger ?? null, reachable: (sha) => kept.has(sha) });
    if (rebuilt) input.context.ledger = rebuilt;
  }
  // A run with no plan (a PR task) whose last ledger is all committed starts a new round on new findings: it starts from an empty
  // ledger, so the agent seeds one slice per finding with slice_init and does not inherit the last round's rows (FB-005).
  // A ledger with a slice not yet committed is a resumed attempt and is kept.
  if (pack === "implementing" && (input.plan?.slices?.length ?? 0) === 0 && input.priorFindings.length > 0 && input.context.ledger && input.context.ledger.slices.length > 0 && input.context.ledger.slices.every((s) => s.status === "committed")) {
    delete input.context.ledger;
  }

  // A parallel writer reads its own steps in full and the others in a line each, starts from a ledger of its steps alone, and has the turns and time of a plan of that size.
  if (writerRun) {
    const all = (input.plan?.slices ?? []).flatMap((s) => (Slice.safeParse(s).success ? [Slice.parse(s)] : []));
    if (input.plan) input.plan = { ...input.plan, slices: writerSlices(all, extra.writer!.steps) };
    input.context.writer = { steps: extra.writer!.steps, locked: extra.writer!.locked };
    input.context.ledger = extra.writer!.ledger;
    const group = limitsFor({ pack, slices: all.filter((_, i) => extra.writer!.steps.includes(i + 1)), approvals: context.approvals, ...(policy.limits ? { repo: policy.limits } : {}) });
    input.limits = { maxTurns: group.maxTurns, timeoutMs: Math.floor(Math.min(group.timeoutMs, Math.max(1, context.budgetMinutes ?? Number.POSITIVE_INFINITY) * MINUTE)) };
  }

  // What the run's turns and time came to and why (the card's size, the repo's luna.yaml, or the pack's default), said as an event so the board can show it.
  const applied = limitsFor({ pack, ...((extra.plan?.slices ?? input.plan?.slices) ? { slices: (extra.plan?.slices ?? input.plan?.slices)! } : {}), approvals: context.approvals, ...(policy.limits ? { repo: policy.limits } : {}), requests: Math.max(extra.threads?.threads.length ?? 0, input.context.plan?.replan?.requests?.length ?? 0, 1), work: workOf(pack, { approvals: context.approvals, criteria: input.task.criteria, ci: input.context.ci, review: input.context.review, parity: input.context.parity, parityPlan: input.context.parityPlan }), ...(extra.limitsBump ? { bump: extra.limitsBump } : {}) });
  if (applied.by !== "default") engineEvents.push({ at: new Date().toISOString(), kind: "limits", payload: { pack, maxTurns: input.limits.maxTurns, timeoutMs: input.limits.timeoutMs, by: applied.by, ...(extra.limitsBump ? { retried: true } : {}) } });

  if (clamped) engineEvents.push({ at: new Date().toISOString(), kind: "limits", payload: { pack, sandbox: clamped } });

  // The implementer's helper (RFC 0013, phase 5): whether it may hand a UI slice to the ui-designer, from the machine's own facts.
  if (writerRun) input.context.delegation = { available: false, reason: "a parallel writer builds its own steps" };
  const delegating = pack === "implementing" && !extra.checkout && !writerRun && writableHelper(PACKS.implementing) !== null;
  const planned = (input.plan?.slices ?? []).flatMap((slice) => {
    const parsed = Slice.safeParse(slice);
    return parsed.success ? [parsed.data] : [];
  });
  const designSettingsOf = designSettings(policy.design);
  const designRef = delegating ? (extra.design ?? designRefOf({ text: `${task.title}\n${task.description}`, attachments: cardOf(task).attachments, settings: designSettingsOf })) : null;
  if (delegating) {
    const reason = await (async (): Promise<string | null> => {
      const gitProblem = await deps.gitProblem?.().catch(() => null);
      if (gitProblem) return `git is too old for the helper's pick: ${gitProblem}`;
      if (designSettingsOf.off) return "design is off for this repo";
      if (await deps.design?.cardOff?.(task.id).catch(() => false)) return "design is off for this card";
      if (!designRef) return "the card has no design reference";
      if ((await deps.design?.budget?.(task.id).catch(() => null))?.spent) return "the design budget is spent";
      const roots = await webRoots(deps.fs, workspace.path);
      return planned.some((slice) => isUiSlice(slice.touchpoints, roots)) ? null : "no slice of the plan is a pure UI slice";
    })();
    const writer = writableHelper(PACKS.implementing)!;
    input.context.delegation = reason ? { available: false, reason } : { available: true, helper: { role: writer.role, engine: writer.engine } };
  }

  // Watches the transcript as it streams: a loop on one call is stopped before it spends the turn budget.
  const detector = new StuckDetector();
  // The SDK's session transcripts live per task on the host: a session outlives the attempt,
  // you can read it, and a later run can resume it.
  const sessionMount = join(deps.stateDir, "tasks", task.id, "session");
  await mkdir(sessionMount, { recursive: true });
  // Only this engine's credential, and its helpers' on other engines (delegated inside the
  // container), prepared under the run folder and released once the container is gone. One only
  // one run may hold at a time (the Codex login) is waited for within the stage's own timeout, and
  // the wait is said on the task, not left a silent hang.
  let credential;
  try {
    const note = (line: string) => void context.note?.(line).catch(() => {});
    credential = await prepareStageCredentials(deps.credentials, PACKS[pack], choice.engine, runDir, {
      signal: context.signal,
      timeoutMs: input.limits.timeoutMs,
      onWait: note,
      repo: task.repoPath,
      note,
    });
  } catch (error) {
    if (!(error instanceof NoCredentialError || error instanceof CredentialWaitError)) throw error;
    return { outcome: "fail", detail: { error: error.message }, ...(engineEvents.length ? { events: engineEvents } : {}) };
  }
  // From here to the container's end the credential is released whatever throws: the real token (`<runDir>/relay/anthropic`) or a secret file is never left for the prune.
  const releaseOnce = credential.release.bind(credential);
  let released: Promise<void> | null = null;
  credential = { ...credential, release: () => (released ??= Promise.resolve(releaseOnce()).then(() => {})) };
  const guard = async <T>(step: () => Promise<T>): Promise<T> => {
    try {
      return await step();
    } catch (error) {
      await credential.release().catch(() => {});
      throw error;
    }
  };
  const identity = limits.writable ? await guard(() => deps.git.gitIdentity(task.repoPath!)) : null;
  // What the run commits comes back as bundles in /out/bundles, read like a fetch from an untrusted server: the host never reads the agent's own repository.
  const importer = extra.checkout || isolated
    ? null
    : deps.git.bundleImporter({
        path: workspace.path,
        branch: workspace.branch,
        runId: context.runId,
        dir: join(runDir, "out", BUNDLES_DIR),
        // The card's branch shows in the user's repository too, written by the machine; a refusal is a note. A fresh workspace (Verify, a fix or
        // merge round) is not the card's: what it commits is shown only once the round brings it back and pushes it, never as it stands (a merge
        // round's temporary commit holds conflict markers).
        onAccepted: async () => {
          if (await deps.git.isFreshWorkspace(workspace.path)) return;
          const shown = await deps.git.publishBranch(task.repoPath!, workspace.path, workspace.branch);
          if (!shown.ok) await context.note?.(shown.note).catch(() => {});
        },
      });
  // Implementing: every slice that turns committed is pushed as it lands, one push at a time.
  const pushes = { attempted: 0, ok: 0 };
  let lastPushed: string | null = null;
  const pushErrors: string[] = [];
  let watch: ReturnType<typeof buildWatch> | null = null;
  let pushing: Promise<void> = Promise.resolve();
  // Where the scope is measured from (see the comment below), moved past default-branch history the branch merged since (`scopeStartOf`).
  const scopeFrom = !writerRun && input.plan != null ? (extra.scopeBase ?? context.firstInputCommit ?? (context.attempt === 1 ? inputCommit : null)) : inputCommit;
  const scopeStart = scopeFrom && !writerRun && input.plan != null && task.repoPath && pack === "implementing" && !extra.checkout ? await guard(() => deps.git.scopeStartOf(workspace.path, task.repoPath!, scopeFrom)) : scopeFrom;
  // The implementer's helper (RFC 0013, phase 5): made before the container starts, with the build watch's handlers below (the watch snapshots the checks folder when it is built).
  const startedAt = Date.now();
  const helperCoordinator: HelperRuns | null =
    input.context.delegation?.available && importer
      ? (deps.helperRuns ?? helperRuns)({
          taskId: task.id,
          cardPath: workspace.path,
          outDir: join(runDir, "out"),
          context,
          signal: context.signal,
          importer,
          facts: async () => {
            const budget = await deps.design?.budget?.(task.id).catch(() => null);
            const off = designSettingsOf.off || Boolean(await deps.design?.cardOff?.(task.id).catch(() => false));
            const claude = PACKS.ui_design.engines.allowed.find((e) => credentialOwner(e) === "claude");
            return {
              slices: planned,
              webRoots: await webRoots(deps.fs, workspace.path),
              designRef,
              designOff: off,
              designBudget: { spent: Boolean(budget?.spent), minutesLeft: budget?.minutesLeft ?? Number.POSITIVE_INFINITY },
              implementerMinutesLeft: Math.max(0, input.limits.timeoutMs / MINUTE - (Date.now() - startedAt) / MINUTE),
              implementerEngine: choice.engine,
              repoEngine: policy.engines.ui_design ?? null,
              claudeAvailable: claude ? (await deps.credentials.check(claude, { repo: task.repoPath }).catch(() => ({ available: false }))).available : false,
              protectedPaths: extra.testsFiles ?? [],
            };
          },
          fs: deps.fs,
          helperWorkspace: deps.git.helperWorkspace,
          takeHelperCommits: deps.git.takeHelperCommits,
          branch: workspace.branch,
          identity: identity ?? { name: "Luna Machine", email: "luna@localhost" },
          git: { pickOnto: deps.git.pickOnto, pickBundle: deps.git.pickBundle, advanceBranch: deps.git.advanceBranch, landInWorktree: deps.git.landInWorktree, isAncestor: deps.git.isAncestor, dropHelperRefs: deps.git.dropHelperRefs, pickedRef: deps.git.pickedRef },
          publish: async () => {
            const shown = await deps.git.publishBranch(task.repoPath!, workspace.path, workspace.branch);
            return shown.ok ? { ok: true } : { ok: false, note: shown.note };
          },
          note: async (text) => void (await context.note?.(text)),
          runHelper: (helperContext, helperExtra) => runAgent(deps, helperContext, "ui_design", helperExtra),
          runExtra: () => ({
            ...(designRef ? { design: designRef } : {}),
            ...(extra.scenarioTests?.length ? { scenarioTests: extra.scenarioTests } : {}),
            ...(extra.testsFiles?.length ? { testsFiles: extra.testsFiles } : {}),
            ...(extra.inlineTests?.length ? { inlineTests: extra.inlineTests } : {}),
          }),
          emit: context.emit ?? (async () => {}),
          priorPicked: (await deps.design?.picked?.(task.id).catch(() => [])) ?? [],
          log: (line) => void context.note?.(line).catch(() => {}),
        })
      : null;
  helperHold.runs = helperCoordinator ?? undefined;
  // The machine's side of the checks the implementer asks for: a red slice and the change's scope.
  const checks =
    (pack === "implementing" || helperRun) && !extra.checkout
      ? buildChecks({
          outDir: join(runDir, "out"),
          repoPath: task.repoPath,
          worktree: workspace.path,
          // The feature route measures the scope over the card's whole change, so a fix run that changes nothing still sees what an earlier run committed: from the vetted tests commit, else the commit the card's first implementing run started from (the machine's own stage_runs row; the first run's own start, read by the host before the container ran). Never from a ref or a later run's commit: with none of them the check fails closed. A route with no plan keeps the run's own commit.
          // The helper is measured from the base it started at, over its one slice's files, and holds none of the implementer's.
          // Read at each check: the sweep may rebase the card onto the default branch during the run (base red too) and move
          // context.firstInputCommit; from then on the scope counts from the new base, so the default branch's own files are never the card's.
          get inputCommit() {
            if (helperRun) return extra.helper!.base;
            return !extra.scopeBase && context.firstInputCommit && context.firstInputCommit !== scopeFrom ? context.firstInputCommit : scopeStart;
          },
          slices: input.plan?.slices ?? [],
          planned: helperRun ? [...extra.helper!.slice.touchpoints] : plannedFiles(input.plan),
          planPresent: helperRun || input.plan != null,
          ...(helperRun ? { locks: () => ({ other: [...extra.helper!.locks.theirs], owner: "implementer" as const }) } : {}),
          // A parallel writer is measured from the commit its workspace was made at, over its own steps' files, and holds none of the other writers'.
          ...(writerRun ? { locks: () => ({ other: [...extra.writer!.locked], owner: "writer" as const }) } : {}),
          ...(helperCoordinator ? { locks: () => helperCoordinator.delegatedLockSets().map((l) => ({ other: l.files, owner: "ui-designer" as const, since: l.base })), picked: helperCoordinator.picked } : {}),
          ...(extra.scenarioTests?.length ? { scenarioTests: extra.scenarioTests } : {}),
          ...(extra.testsFiles?.length ? { protectedPaths: extra.testsFiles } : {}),
          // The tests a person unlocked: the final scope check does not count their edits or removal against the change.
          ...(context.unlockedTests?.length ? { unlocked: context.unlockedTests } : {}),
          // What earlier runs of the card declared: this run's scope is the card's whole change, so their files stay declared.
          ...(context.acceptedOutOfMap?.length ? { accepted: context.acceptedOutOfMap } : {}),
          ...(context.passedBuildCommit && !own ? { passedAt: context.passedBuildCommit } : {}),
          // The head the card's checks and reviews last passed whole: a scenario test as it was there is not this run's change (a re-plan after review).
          ...(task.evidence?.commitSha && !own ? { vettedAt: task.evidence.commitSha } : {}),
          ...(extra.inlineTests?.length ? { inlineTests: extra.inlineTests } : {}),
          ...(task.repoPath ? { repoFiles: (paths: string[]) => deps.git.onDefaultBranch(task.repoPath!, paths) } : {}),
          get decide() {
            return deps.decide ?? null;
          },
          overrides: policy.decisions,
          truth: deps.truth ?? null,
          taskId: task.id,
          git: deps.scopeGit ?? { nameStatus: async (from, to) => (await importer?.sync(), deps.git.diffNameStatus(workspace.path, from, to)), diff: async (from, to) => (await importer?.sync(), deps.git.diffText(workspace.path, from, to)), commitFiles: async (from, to) => (await importer?.sync(), deps.git.commitFiles(workspace.path, from, to)) },
          log: (line) => void context.note?.(line).catch(() => {}),
        })
      : null;
  // Triage's board search: the same mailbox, answered over this task's own repository only.
  const cardSearch =
    (pack === "triage" || pack === "question_council") && deps.cards
      ? cardSearchAnswers({ outDir: join(runDir, "out"), search: (query) => deps.cards!.search({ repoPath: task.repoPath, selfId: task.id, selfSource: sourceKindOf(task), query }) })
      : null;
  // The loop guard's question: any agent pack that runs shell commands has a guard to ask it (the machine's economy input says `judge: true` for the same packs).
  const loopJudge =
    PACKS[pack].kind === "agent" && PACKS[pack].access.commands.length > 0
      ? loopAnswers({
          pack,
          writable: PACKS[pack].writable,
          repoPath: task.repoPath,
          get decide() {
            return deps.decide ?? null;
          },
          overrides: policy.decisions,
          log: (line) => void context.note?.(line).catch(() => {}),
        })
      : null;
  // The run's bridged design tools (RFC 0013), set just before the container starts.
  let design: { mcp: Mcp; answer: ReturnType<typeof mcpAnswers>; log: Parameters<typeof mcpAnswers>[0]["log"] } | null = null;
  // The no-progress stop (RFC 0014): Build's writers only. The watch decides; this ends the container through its own signal, and the result says why.
  const noProgressMinutes = (pack === "implementing" && !helperRun) || pack === "build_tests" ? (policy.factory.build.no_progress_minutes ?? 0) : 0;
  const stall = new AbortController();
  let stalled: NoProgressStop | null = null;
  const slotBox =
    slotted && deps.runSlots
      ? slotMailbox({ slots: deps.runSlots.keeper, container, card: task.id, full: size, writing: writingSize, resize: deps.runSlots.resize, limitMs: deps.runSlots.limitMs ?? SLOT_LEASE_MS, emit: (kind, payload) => void Promise.resolve(context.emit?.(kind, payload)).catch(() => {}) })
      : null;
  // The tool-call guard's policy for this run (RFC 0012, Track C), set in `context.guard` below. These are bound before the watch can start.
  let guardBox: RunGuardJudge | null = null;
  const guardAnswersDir = join(runDir, "guard-answers");
  let holdsOnNotice = false;
  let guardNoticed = false;
  const startWatch = (): void => {
    if ((!checks && !cardSearch && !loopJudge && !design && noProgressMinutes <= 0 && !slotBox && !guardBox && !holdsOnNotice) || watch) return;
    const hostExec = deps.hostExec;
    watch = buildWatch({
      outDir: join(runDir, "out"),
      every: deps.watchEvery ?? 2000,
      log: (line) => void context.note?.(line).catch(() => {}),
      // Build's minutes count working time: the heartbeat's gaps are where the host slept or the run waited (packages/domain/src/build/build-budget.ts).
      ...(noProgressMinutes > 0 ? { noProgress: { minutes: noProgressMinutes, ...(deps.progressClock ? { clock: deps.progressClock } : {}), onStop: (stop: NoProgressStop) => ((stalled = stop), stall.abort()) } } : {}),
      ...(pack === "implementing" && !helperRun ? { onAlive: () => { if (!slotBox?.waiting()) void Promise.resolve(context.emit?.("build.alive", {})).catch(() => {}); }, aliveEvery: ALIVE_EVERY_MS } : {}),
      ...(checks ? { onRed: async (...a: Parameters<typeof checks.onRed>) => (await importer?.sync(), checks.onRed(...a)), onScopeRequest: async (...a: Parameters<typeof checks.onScopeRequest>) => (await importer?.sync(), checks.onScopeRequest(...a)) } : {}),
      ...(cardSearch ? { onCardSearch: cardSearch.onCardSearch } : {}),
      ...(slotBox ? { onSlotRequest: slotBox.onSlotRequest, onSlotRelease: slotBox.onSlotRelease } : {}),
      ...(loopJudge ? { onLoopRequest: loopJudge.onLoopRequest } : {}),
      ...(helperCoordinator ? { onHelperRequest: helperCoordinator.onHelperRequest, onPickRequest: helperCoordinator.onPickRequest, onPickAck: helperCoordinator.onPickAck } : {}),
      // The tool-call guard (RFC 0012). The judge's questions are answered in the read-only folder, with the machine's own copy of the task. For an untrusted card in block mode, the notice stops the container.
      ...(guardBox ? { onGuardRequest: (request: Parameters<RunGuardJudge["review"]>[0]) => guardBox!.review(request, `${task.title}\n${task.description ?? ""}`), guardAnswers: guardAnswersDir } : {}),
      ...(holdsOnNotice ? { onGuardBlock: () => { guardNoticed = true; stall.abort(); } } : {}),
      ...(design ? { onMcpRequest: design.answer, onMcpCapped: (request: Parameters<typeof cappedRow>[0]) => void design!.log(cappedRow(request)) } : {}),
      onCommitted: async (slice) => {
        // A block notice ends this run: no slice comes in and nothing is pushed for a card that waits for a person.
        if (guardNoticed || !checks) return;
        // A slice the ui-designer built and the machine already picked onto the branch: its tip is the machine's, so there is no bundle to take in and no red truth on the implementer.
        const handed = slice.owner === "ui-designer" && slice.commit != null && helperCoordinator?.picked().has(slice.commit) === true;
        if (!handed) await importer?.sync();
        // The helper's commits are the machine's to pick: no checkpoint push of its workspace, and no red truth on the implementer's records.
        if (own) return;
        if (!handed) await checks.onGreen(slice).catch((error: Error) => void context.note?.(`red_check truth: ${error.message}`).catch(() => {}));
        if (!hostExec) return;
        pushing = pushing.then(async () => {
          if (guardNoticed) return;
          // One push per tip: two slices committed on the same HEAD need one checkpoint, and a tip
          // already on the remote is not pushed again.
          await importer?.sync();
          const tip = await deps.git.headCommit(workspace.path).catch(() => null);
          if (tip && tip === lastPushed) return;
          pushes.attempted += 1;
          const landed = await checkpointPush({
            git: deps.git,
            exec: hostExec,
            branch: workspace.branch,
            cwd: workspace.path,
            follows: "green",
            signal: context.signal,
            tip: async () => tip,
            alreadyPushed: lastPushed,
            ...(deps.pushSleep ? { sleep: deps.pushSleep } : {}),
            ...(context.emit ? { emit: context.emit } : {}),
            note: async (text) => {
              pushErrors.push(text);
              await context.note?.(`slice ${slice.id}: ${text}`).catch(() => {});
            },
          });
          if (landed) {
            pushes.ok += 1;
            lastPushed = landed;
          }
        });
        return pushing;
      },
    });
  };
  // The agent starts with a git repository of its own in the folder, made by the machine from the card's: the one the host never reads.
  if (!extra.checkout && !resume) await guard(() => deps.git.refreshScratch(workspace.path, workspace.branch));
  // The machine installs the card's dependencies from its lockfile, no credential in that container: the agent then works with them.
  if (deps.install && limits.writable && !extra.checkout && extra.install !== false && !resume) {
    let installed: InstallOutcome;
    try {
      installed = await deps.install({ taskId: task.id, repoPath: task.repoPath, workspace: workspace.path, commit: inputCommit, trust, signal: context.signal });
    } catch (error) {
      credential.release();
      const broken = envBrokenDetail(error);
      if (broken) return { outcome: "escalated", detail: broken };
      throw error;
    }
    for (const payload of blockedPayloads(installed.blocked, "install")) await Promise.resolve(context.emit?.("sandbox.egress_blocked", payload)).catch(() => {});
    if (!installed.ok) {
      credential.release();
      return { outcome: "escalated", detail: installed.detail };
    }
    for (const note of installed.notes) await context.note?.(note).catch(() => {});
    // How long the install and the prepare steps took, one row: nothing timed them before.
    if (installed.timings?.length) await Promise.resolve(context.emit?.("sandbox.installed", { ms: installed.timings.reduce((sum, t) => sum + t.ms, 0), steps: installed.timings })).catch(() => {});
  }
  // The one agent stage that holds a scoped secret: the browser run, the credential its QA target names (`credential: env:NAME`), by name in the
  // prompt and by value only in the container's environment. Implementing and the rest get none, whatever a check declares.
  let secretValues: Record<string, string> | undefined;
  let qaCredentialNames: string[] = [];
  if (deps.secrets && (BROWSER_PACKS.has(pack) || pack === "recording")) {
    const names = [...new Set((pack === "recording" ? (extra.video?.target ? [extra.video.target] : []) : e2eTarget ? [e2eTarget] : []).flatMap((t) => (t.credential?.startsWith("env:") ? [t.credential.slice(4)] : [])))];
    if (names.length > 0) {
      const loaded = await guard(() => deps.secrets!.load(task.repoPath!, names));
      if (loaded.missing.length > 0) {
        credential.release();
        return { outcome: "escalated", detail: new SecretsMissingError(loaded.missing, deps.secrets.folder(task.repoPath)).detail };
      }
      secretValues = loaded.values;
      qaCredentialNames = names;
    }
  }
  // The run's own list: its engine's owner and each helper's, and for a browser run the hosts of the QA target(s) it may drive.
  const found = PACKS[pack];
  const owners = [credentialOwner(choice.engine), ...(found.kind === "decision" ? [] : helpersOn(found, resolveEngine(choice.engine).runtime).map((h) => credentialOwner(h.engine)))];
  // The stage guard (RFC 0012). An agent pack that has tools gets one, on a Claude engine whose credential the relay serves, because the guard forwards to the relay.
  // The mode is the policy's for the card's trust. Mode `off` or a missing image gives none. A resumed run re-attaches to the guard it started with.
  const askedGuardBase = stageGuardOf({ pack: found, engineRuntime: resolveEngine(choice.engine).runtime, relayed: credential.relay !== undefined, image: deps.guardImage, bounds: policy.bounds, trust, journalDir: join(runDir, "guard") });
  // The guard's judge. A new guard gets one when the machine serves a judge and a Jev credential can run its pack.
  // Without one, the guard has no judge. Then the block severity of an untrusted ticket drops one step, from high to medium.
  // So the scan alone blocks the findings that the judge would have weighed.
  const judged = askedGuardBase !== null && !resume && deps.guardJudge !== undefined && (await deps.guardJudge.available().catch(() => false));
  // `stageGuardPolicy` also sets the factory's gate, so the two layers use one severity. A resumed run keeps the severity it started with.
  const askedGuard = askedGuardBase && { ...askedGuardBase, blockSeverity: stageGuardPolicy(policy.bounds ?? DEFAULT_GUARD_BOUNDS, trust, judged || !!resume).blockSeverity };
  // The factory's own gate (RFC 0012, Track C) needs neither the relay nor the guard image. It has a judge when the machine has one and a Jev credential can run its pack.
  const factoryJudged = found.kind === "agent" && !resume && deps.guardJudge !== undefined && (await deps.guardJudge.availableFor("factory").catch(() => false));
  const guardPolicy = found.kind === "agent" ? stageGuardPolicy(policy.bounds ?? DEFAULT_GUARD_BOUNDS, trust, factoryJudged, task.route) : null;
  if (guardPolicy) input.context.guard = guardPolicy.judge ? { ...guardPolicy, answers: GUARD_ANSWERS_MOUNT } : guardPolicy;
  // A notice from the container only makes the outcome stricter: it stops an untrusted card in block mode, and never anything else.
  holdsOnNotice = guardPolicy !== null && guardPolicy.mode === "block" && trust === "untrusted";
  const egress = deps.egress
    ? await guard(() => deps.egress!.for({ repoPath: task.repoPath, kind: egressKindOf(found), owners: [...new Set(owners)], ...(judged && deps.guardJudge ? { judgePort: deps.guardJudge.port } : {}), ...(credential.relay ? { relayed: ["claude" as const] } : {}), targets: found.kind !== "decision" && found.network === "full" && (BROWSER_PACKS.has(pack) || pack === "recording") ? targetHosts(input.context.qaTargets ?? []) : [] }))
    : undefined;
  // The bridged design tools (RFC 0013): only for a pack that names some, in a repo that has not turned them off, with a client of this run's own.
  const designDir = join(runDir, "design");
  // The machine's own scan of bridged calls: agent code can write the mailbox, so the arguments are checked here too (RFC 0012, Track C).
  const bridgeScan = bridgeGuard(guardPolicy, input);
  if (guardPolicy && egress?.allow?.length && input.context.guard) input.context.guard = { ...input.context.guard, knownHosts: egress.allow.slice(0, 100) };
  const grants = (found.kind === "decision" ? [] : found.access.bridge);
  if (grants.length > 0 && deps.mcpFor && policy.design !== "off" && !resume) {
    const mcp = deps.mcpFor();
    const log = (row: McpCallRow) => context.emit?.("design.mcp_call", { ...row });
    try {
      const { tools, notes } = await bridgeFor({ mcp, pack: grants, repo: policy.design?.servers ?? {}, trust, untrusted: deps.mcpUntrusted ?? "deny" });
      for (const note of notes) await context.note?.(note).catch(() => {});
      input.bridge = tools;
    } catch (error) {
      await mcp.close().catch(() => {});
      throw error;
    }
    if (input.bridge.length > 0) {
      // The container mounts it read-only: made here, it is the machine's, not a root-owned folder the daemon creates.
      await mkdir(designDir, { recursive: true }).catch(async (error) => {
        await mcp.close().catch(() => {});
        throw error;
      });
      design = { mcp, answer: mcpAnswers({ mcp, bridge: input.bridge, designDir, log, ...(bridgeScan ? { screen: (request) => { const refusal = bridgeScan.screen(request); if (refusal !== null && holdsOnNotice) stall.abort(); return refusal; } } : {}) }), log };
    } else {
      await mcp.close().catch(() => {});
    }
  }
  let sandbox: SandboxResult;
  // The judge's key is made as the run starts, so a failure before that leaves none behind. The sandbox revokes it when the run's network goes.
  let judge: NonNullable<NonNullable<SandboxRun["guard"]>["judge"]> | null = null;
  const guardWithJudge = (): SandboxRun["guard"] | undefined => {
    const registry = deps.guardJudge;
    if (!judged || !registry || !askedGuardBase) return askedGuard ?? undefined;
    const token = registry.register(task.id, trust, context.runId);
    let taken = false;
    judge = { url: `http://host.docker.internal:${registry.port}/v1`, failClosed: guardOf(policy.bounds ?? DEFAULT_GUARD_BOUNDS, trust).failClosed, token, revoke: () => { if (!taken) { taken = true; registry.revoke(token); } } };
    return { ...askedGuardBase, judge };
  };
  // The judge's answer folder lives as long as the run: made before the container, removed after it and the watch are gone.
  let boxClosed = false;
  const closeGuardBox = async (): Promise<void> => {
    if (!boxClosed) guardBox?.close();
    boxClosed = true;
    if (guardPolicy?.judge) await rm(guardAnswersDir, { recursive: true, force: true }).catch(() => {});
  };
  try {
  if (guardPolicy?.judge && deps.guardJudge) {
    guardBox = deps.guardJudge.openRun(context.runId, task.id, trust);
    await mkdir(guardAnswersDir, { recursive: true });
  }
  const guardSpec = guardWithJudge();
  sandbox = await deps.sandbox({
    ...(egress ? { egress } : {}),
    ...(guardBox ? { guardAnswers: guardAnswersDir } : {}),
    ...(guardSpec ? { guard: guardSpec } : {}),
    ...(secretValues ? { secrets: secretValues } : {}),
    ...(extra.redactValues ? { redactValues: extra.redactValues } : {}),
    ...(extra.alsoJoin?.length ? { alsoJoin: extra.alsoJoin } : {}),
    ...(extra.noProxy?.length ? { noProxy: extra.noProxy } : {}),
    name: container,
    attach: Boolean(resume),
    // The verifier never sees the card's shared agent session: it reviews from the plan, the scenarios and the Build Report, not the implementer's trail.
    // Nor does a ui-designer helper (it reads third-party design text and runs beside the implementer): it could plant settings or a transcript the implementer resumes.
    // Nor does a parallel writer: several run at once, and what one leaves there the next would resume.
    ...(pack === "verifying" || own ? {} : { sessionMount }),
    cacheVolume: deps.sandboxPort.cacheVolumeFor(task.repoPath, size.cacheTrust),
    image: BROWSER_PACKS.has(pack) ? deps.qaImage : pack === "recording" ? (deps.videoImage ?? deps.qaImage) : stageImage,
    runDir,
    worktree: workspace.path,
    writable: limits.writable,
    gitDir,
    limits: writingSize ? { ...size, cpu: writingSize.cpu, memoryGb: writingSize.memoryGb } : size,
    ...(writingSize ? { fullSize: size } : {}),
    gitIdentity: identity,
    // The repo's services run beside every stage that runs its code; a read-only stage only reads.
    services: limits.writable ? policy.services : {},
    input: input as unknown as Record<string, unknown>,
    // The input's budget, which implementing scales with the plan's slice count.
    timeoutMs: input.limits.timeoutMs,
    credential: { env: credential.env, mounts: credential.mounts, ...(credential.relay ? { relay: credential.relay } : {}) },
    labels: { "dev.hardness.task": task.id },
    mounts: [
      ...(graphContext && graphDir ? [{ host: graphDir, container: GRAPH_MOUNT, readOnly: true }] : []),
      ...(design ? [{ host: designDir, container: DESIGN_MOUNT, readOnly: true }] : []),
      // The worktree's `.git` file points at its admin dir: read-only, so no stage can repoint the checkout.
      ...(extra.mounts ?? []),
    ],
    // The graph's path for the pack, and what the stage container needs to continue the machine's trace.
    extraEnv: { ...(graphContext && graphDir ? { LUNA_GRAPH: GRAPH_FILE } : {}), ...(pack === "recording" ? RECORDING_ENV : {}), ...(context.traceEnv ?? {}), ...(qaCredentialNames.length > 0 ? { LUNA_QA_CREDENTIALS: qaCredentialNames.join(",") } : {}) },
    signal: noProgressMinutes > 0 || holdsOnNotice ? AbortSignal.any([context.signal, stall.signal]) : context.signal,
    onStarted: () => startWatch(),
    onLine: (line) => ((watch as ReturnType<typeof buildWatch> | null)?.observe(line), detector.feed(line)),
  }).then(
    async (ended) => {
      // An abort, a timeout or a stuck stop ends the helper before the credential goes: nobody is left holding files for a run that is over.
      if (ended.aborted || ended.timedOut || ended.stuck) await helperCoordinator?.cancel().catch(() => {});
      return ended;
    },
    async (error) => {
      await helperCoordinator?.cancel().catch(() => {});
      throw error;
    },
  ).finally(async () => {
    // A fake or resumed sandbox may never call onStarted; the watch still covers its run.
    startWatch();
    await (watch as ReturnType<typeof buildWatch> | null)?.stop();
    // The container is gone: its lease and its place in the queue go with it.
    slotBox?.end();
    await closeGuardBox();
    await pushing;
    await (design as { mcp: Mcp } | null)?.mcp.close().catch(() => {});
    credential.release();
  });
    ran.container = true;
  } catch (error) {
    // The run's network went with the sandbox, or was never made. The judge's key goes too.
    (judge as { revoke(): void } | null)?.revoke();
    await closeGuardBox();
    const broken = envBrokenDetail(error);
    if (!broken) throw error;
    return { outcome: "escalated", detail: broken };
  }
  // A run that had secrets: what its tools wrote into the files it left is cleaned before anything reads the packet, and every string of
  // what is ingested below is cleaned where it is made.
  const known = { ...(extra.redactValues ?? {}), ...(secretValues ?? {}) };
  const redact = secretRedactor(known);
  const hasSecrets = Object.keys(known).length > 0;
  if (hasSecrets) await deps.fs.redactFiles(join(runDir, "out", "files"), redact);
  for (const payload of blockedPayloads(sandbox.blocked, "stage")) await Promise.resolve(context.emit?.("sandbox.egress_blocked", payload)).catch(() => {});
  // The guard's journal, read now while the run's folder is still there. Each entry is a card event. The outcome is not changed here.
  // Both layers write one: SafeAgents' file and the factory's `guard.call` events. The factory's lines are read for every run that has a gate.
  const safeagentsJournal = sandbox.guard ? await deps.sandboxPort.readGuardJournal(sandbox.guard.journalPath) : null;
  const factoryJournal = guardPolicy && guardPolicy.mode !== "off" ? await deps.sandboxPort.readGuardCalls(join(runDir, "out")) : null;
  const guardEntries: GuardEntry[] = await recordGuardEntries(context, [safeagentsJournal, factoryJournal, bridgeScan && bridgeScan.entries.length > 0 ? { entries: bridgeScan.entries, skipped: 0, truncated: false } : null].filter((j): j is GuardJournal => j !== null));

  const base: StageResult = {
    outcome: "fail",
    ...(engineEvents.length ? { events: engineEvents } : {}),
    // A checkout run has no workspace of the task's own to record.
    ...(extra.checkout || own || isolated ? {} : { workspace: { branch: workspace.branch, worktreePath: workspace.path } }),
    run: { containerId: container, transcriptPath: sandbox.transcriptPath, inputCommit },
  };
  // However this run ends without a clean, committed answer, the next attempt should not
  // inherit whatever it left half-edited on disk.
  const dirty = async <T>(result: T): Promise<T> => {
    if (limits.writable) await deps.git.resetWorktree(workspace.path);
    return result;
  };
  // What the run left in its ledger survives an abort, a timeout or a stuck stop: the next attempt resumes from it.
  const keptLedger = async () => {
    try {
      return Ledger.parse(JSON.parse(await deps.fs.readRegularFile(join(runDir, "out", STAGE_FILE.ledger), 4 * 1024 * 1024)));
    } catch {
      return null;
    }
  };
  const failed = async (error: string, extraDetail: Record<string, unknown> = {}): Promise<StageResult> => {
    const ledger = await keptLedger();
    // Whatever text the container left (the stuck line, the ingest error's message, the kept ledger) is cleaned of the run's secrets before it is stored.
    const detail = { error, ...extraDetail, ...(ledger ? { ledger } : {}), ...(pushes.attempted ? { pushes } : {}) };
    return dirty({ ...base, detail: hasSecrets ? (redactDeep(detail, redact) as Record<string, unknown>) : detail });
  };

  // The gate. A ticket from outside the team whose guard blocked a call is held for a person. Nothing is imported or ingested.
  // The factory's own gate is live inside the container, and the machine reads its calls after the run as the second check. A trusted ticket only had the events above.
  // A block notice (`guardNoticed`) held the run already: it can only add to the hold, never lift one.
  const blockedEntries = guardEntries.filter((entry) => entry.verdict === "blocked");
  const blockedCalls = blockedEntries.length;
  // The agent's code can delete the notice and write to the factory's files. So an untrusted card in block mode is also held in two more cases.
  // One: the factory's journal was cut, or has a line the machine could not read. Two: the factory's own result says its gate ended the run.
  const strict = trust === "untrusted" && guardPolicy?.mode === "block";
  const journalUnsure = strict && factoryJournal !== null && (factoryJournal.truncated || factoryJournal.skipped > 0);
  const resultEnded = strict && (await deps.fs.readRegularFile(join(runDir, "out", STAGE_FILE.result), 4 * 1024 * 1024).then((text) => text.includes(GUARD_RUN_ENDED), () => false));
  const guardHeld = trust === "untrusted" && (blockedCalls > 0 || guardNoticed || journalUnsure || resultEnded);
  const guardSources = (["safeagents", "factory", "machine"] as const).filter((source) => blockedEntries.some((entry) => entry.source === source) || (source === "factory" && (guardNoticed || journalUnsure || resultEnded)));
  // The helper's end (RFC 0013, D7, D8). After a pass, the machine picks the helper's commits onto the branch and puts them in the folder.
  // This happens before the machine takes in the run's own commits below. After any other end, the machine cancels the helper.
  // A run that the guard holds is a failed run here: no helper commit lands on a card that waits for a person.
  if (helperCoordinator) {
    const ended = guardHeld || sandbox.aborted || sandbox.timedOut || sandbox.stuck ? "fail" : await peekOutcome(deps.fs, join(runDir, "out", STAGE_FILE.result));
    helperHold.escalation = await helperCoordinator.afterRun(ended).catch((error: Error) => (void context.note?.(`the helper's end failed: ${safe(error.message).slice(0, 200)}`).catch(() => {}), null));
  }
  if (guardHeld) {
    return {
      ...base,
      outcome: "escalated",
      detail: {
        escalation: "guard_blocked",
        reason: blockedCalls > 0 ? `The stage guard blocked ${blockedCalls} tool call(s).` : journalUnsure && !guardNoticed && !resultEnded ? "The stage guard's record of this run is not complete." : "The stage guard ended this run after a blocked tool call.",
        guard: { blocked: blockedCalls, sources: guardSources, ...(guardNoticed ? { notice: true } : {}), ...(journalUnsure ? { incomplete: true } : {}) },
        options: ["read the guard events on the ticket, then retry the stage", "abandon the ticket"],
      },
    };
  }

  // A nested repository (a `.git` below the folder's top level) is data no host git may read: with a gitlink for it git would start a
  // child in it and read its own configuration. The walk follows no link; what it finds is removed by plain file removal, and the run fails.
  if (!extra.checkout) {
    const nested = deps.git.removeNestedRepositories(workspace.path);
    if (nested.length > 0) return failed(`the run left a nested repository (${nested.join(", ")}); it was removed and nothing in the folder was read by git`);
  }
  // The run's commits come into the card's repository first, whatever way it ended: only as a fast-forward of the card's branch.
  const imported = importer ? await importer.sync() : null;
  if (imported && !imported.ok) {
    if (imported.kind === "head_moved") return { ...base, outcome: "escalated", detail: { escalation: "head_moved", reason: imported.reason, options: [] } };
    return failed(`the run's commits could not be taken in: ${imported.reason}`);
  }
  // The watch ended this run for want of progress (its own abort, not a person's: `context.signal` is untouched): the commits are in, and the stop says what to do.
  const noProgress = stalled as NoProgressStop | null;
  if (noProgress && !context.signal.aborted) return failed(noProgress.reason, { noProgress: true, options: noProgress.options, fault: noProgress.fault, tried: noProgress.tried, ...(noProgress.failing ? { failing: noProgress.failing } : {}) });
  if (sandbox.aborted) return failed("aborted");
  if (sandbox.timedOut) return failed(`timed out after ${input.limits.timeoutMs / MINUTE} minutes`);
  if (sandbox.stuck) return failed(`stuck: ${sandbox.stuck}`);

  let ingested;
  try {
    ingested = await ingestStageOutput({ outDir: join(runDir, "out"), runId: context.runId, stateDir: deps.stateDir, pack });
    if (hasSecrets) ingested = redactDeep(ingested, redact) as typeof ingested;
  } catch (error) {
    const missing = (error as NodeJS.ErrnoException)?.code === "ENOENT";
    return failed(
      missing
        ? `the container left no result (exit code ${sandbox.exitCode}); see the transcript`
        : String((error as Error).message ?? error),
      // Docker's own codes for a container that could not be created or started (125, 126, 127): the environment, not the change.
      missing && [125, 126, 127].includes(Number(sandbox.exitCode)) ? { envBroken: true } : {},
    );
  }
  const { output } = ingested;
  // A runner image built before `StageInput.effort` strips the key and runs at the pack's own effort: nothing else would say so.
  // Not on a re-attached run: its container started with the input of before the restart, while this one is rebuilt from today's luna.yaml.
  if (!resume && input.effort && output.run?.effort !== input.effort) {
    const reason = `${pack} was asked to run at ${input.effort} effort and ${output.run?.effort ? `ran at ${output.run.effort}` : "reported none"}: the runner image may be older than this build (pnpm images)`;
    engineEvents.push({ at: new Date().toISOString(), kind: "engine", payload: { pack, engine: choice.engine, reason } });
    await context.note?.(reason).catch(() => {});
  }
  const mapped = toStageResult(ingested);
  if (pushes.attempted) mapped.detail = { ...mapped.detail, pushes };
  const merged = (result: StageResult): StageResult => ({
    ...base,
    ...result,
    run: { ...base.run, ...result.run },
    ...(engineEvents.length ? { events: [...engineEvents, ...(result.events ?? [])] } : {}),
  });

  // A usage window spent mid-run leaves no answer: pause until it resets. A run that still
  // finished with one keeps it; the answer is paid for, and the next stage finds out for
  // itself whether the window is open. The reset time rides along for the record.
  const unfinished = !output.ok || output.outcome === "fail" || (output.answer == null && output.outcome === "pass");
  if (output.rateLimited && unfinished) return dirty(merged({ ...mapped, outcome: "fail", rateLimited: true }));
  if (output.rateLimited) {
    mapped.rateLimited = undefined;
    mapped.detail = { ...mapped.detail, usageWindow: { resetsAt: output.resetsAt ?? null } };
  }
  if (output.outcome === "fail" || !output.ok) {
    return dirty(
      merged({ ...mapped, outcome: "fail", detail: { ...mapped.detail, error: output.error ?? output.summary, runFailed: true } }),
    );
  }
  if (output.outcome === "needs_input") {
    const answered = answerOf(output.answer)?.questions;
    return merged({
      ...mapped,
      detail: {
        summary: output.summary,
        questions: Array.isArray(answered) ? answered : (output.needsInput ?? []),
        ...(output.answer ? { answer: output.answer } : {}),
      },
    });
  }
  if (output.outcome === "test_change") {
    // The request itself (which test, why, what to change) is what the replan and the person at the plan gate read; the summary is one line.
    const asked = (output.answer as { request?: unknown } | null)?.request;
    const request = typeof asked === "string" && asked.trim() ? asked : output.summary;
    return merged({ ...mapped, detail: { request, summary: output.summary, reason: `the implementer asks to change a locked test: ${output.summary}`.slice(0, 600) } });
  }

  // The agent stopped on purpose. Runners before the `escalated` outcome reported this as a pass.
  const stopped = answerOf(output.answer);
  if (output.outcome === "escalated" || stopped?.kind === "escalated") {
    // An escalated card's clone stays exactly as the agent left it: nothing is reset or cleaned. What it left
    // uncommitted is also saved on refs/luna/kept/<run>, so a resume that resets the tree loses nothing.
    let kept: Record<string, unknown> | null = null;
    // A parallel writer's folder is dropped with the writer: its steps are built again by the ordinary run.
    if (limits.writable && !extra.checkout && !writerRun) {
      const saved = await saveKept({ stateDir: deps.stateDir, taskId: task.id, runId: context.runId, path: workspace.path, keepHours: policy.factory.sandbox.keep_hours, git: deps.git, process: deps.process });
      kept = saved.ok ? { path: saved.path, ref: saved.ref, until: saved.until, keepHours: policy.factory.sandbox.keep_hours } : { path: workspace.path, error: saved.reason };
    } else if (limits.writable) {
      await dirty(null);
    }
    return (
      merged({
        ...mapped,
        outcome: "escalated",
        detail: {
          ...mapped.detail,
          summary: output.summary,
          reason: typeof stopped?.reason === "string" && stopped.reason ? stopped.reason : output.summary,
          options: Array.isArray(stopped?.options) ? stopped.options : [],
          escalation: EscalationReason.safeParse(stopped?.escalation).data ?? "other",
          ...(kept ? { keptSandbox: kept } : {}),
        },
      })
    );
  }

  // outcome pass
  if (pack === "build_tests") {
    // The writer's own per-scenario red reports (scenario_red), as data: the step judges them, the writer's word decides nothing.
    return merged({ ...mapped, detail: { ...mapped.detail, scenarioReds: await readScenarioReds(join(runDir, "out")) } });
  }
  if (pack === "implementing" || pack === "verifying") {
    // Both commit inside the container; anything left over is not part of the answer.
    const left = await deps.git.dirtyFiles(workspace.path);
    if (left.length > 0) {
      const who = pack === "implementing" ? "implementer" : "verifying";
      const named = left.slice(0, 10).join(", ") + (left.length > 10 ? `, and ${left.length - 10} more` : "");
      // Verifying's own leftover is no finding for Build to fix: the run failed, and verifying runs again (the unanswered path), as for a run that errored.
      if (pack === "verifying") return dirty(merged({ ...mapped, outcome: "fail", findings: [], detail: { error: `${who} left uncommitted changes: ${named}`, runFailed: true } }));
      // The reset below drops these files from the disk, so the next round reads their names here and writes them again, committed.
      const listed = left.slice(0, 10).map((f) => safe(f).slice(0, 200));
      return dirty(merged({
        ...mapped,
        outcome: "fail",
        detail: { error: `${who} left uncommitted changes: ${named}`, uncommitted: listed },
        findings: [{ path: "", line: 0, start_line: null, severity: "scope", title: "uncommitted changes left", body: `The run ended with changes that no commit holds, and the machine removed them from the disk: ${listed.join(", ")}. Make each change that the slice needs again and commit it. Delete anything that is only a probe or a scratch file.`, suggestion_code: null, confidence: 1 }],
      }));
    }
    // A test file on the repository's default branch is locked; implementing has a test_change
    // escape hatch, verifying has none: it may only add a test file or add test cases.
    const nameStatus = await deps.git.diffNameStatus(workspace.path, inputCommit, "HEAD");
    // Locked are the repo's own tests (on its default branch). A test only a card's branch has was written for that work by the harness
    // (a tests step, an earlier card it builds on): the card may fix it. A README card's git-history test failed CI with the implementer
    // forbidden to touch it. Scenario tests stay protected by the scope check (a weakened test is a blocker).
    const touchedTests = lockedFilesTouched(nameStatus);
    const repoTests = touchedTests.length && task.repoPath ? await deps.git.onDefaultBranch(task.repoPath, touchedTests).catch(() => new Set(touchedTests)) : new Set(touchedTests);
    // A test a person approved changing (the plan approved after the implementer's test-change request) is not locked for this card.
    const unlocked = new Set(context.unlockedTests ?? []);
    const locked = touchedTests.filter((path) => repoTests.has(path) && !unlocked.has(path));
    let replayed = false;
    let replayError: string | null = null;
    if (locked.length > 0) {
      // A test file that existed may gain cases (the repo's idiom for a new export), but the
      // tests that were there must still pass against the new code, unchanged. Put the
      // originals back, run the project's test command, then restore the agent's versions.
      // A deleted or renamed-away test file has nothing to replay and stays a hard fail.
      const removed = lockedFilesRemoved(nameStatus).filter((path) => repoTests.has(path));
      const found = removed.length === 0 ? await (deps.detect ?? detectChecksOnDisk)(workspace.path) : null;
      if (found?.test) {
        await deps.git.restoreFiles(workspace.path, inputCommit, locked);
        const [cmd, ...args] = found.test;
        const ran = await (deps.exec ?? ((command, args, options) => deps.process.exec(command, args, options)))(cmd!, args, {
          cwd: workspace.path,
          signal: context.signal,
          timeoutMs: LOCKED_REPLAY_TIMEOUT_MS,
          env: checkEnv(process.env, { ...baseShaEnv(baseCommit), HARDNESS_STAGE: pack }),
          services: policy.services,
          repoPath: task.repoPath,
        });
        await deps.git.resetWorktree(workspace.path);
        if (ran.code === 0) replayed = true;
        else {
          // Exit 127 is "command not found": the suite never ran (vitest not installed, say),
          // which is not the same as the original tests failing. Either way, show the tail.
          const tail = `${ran.stdout}\n${ran.stderr}`.trim().split("\n").slice(-12).join("\n");
          replayError =
            ran.code === 127
              ? `changed existing test file(s), and the test command could not run to prove them (\`${found.test.join(" ")}\`, exit 127; install what it needs first): ${locked.join(", ")}\n${tail}`
              : `changed existing test file(s) and the tests that were there no longer pass: ${locked.join(", ")}\n${tail}`;
        }
      }
    }
    if (replayed) mapped.detail = { ...mapped.detail, lockedFiles: locked, lockedTestsReplayed: true };
    // Where the run left the branch; a later test_change reverts verifying's tests by this.
    mapped.run = { ...mapped.run, outputCommit: await deps.git.headCommit(workspace.path) };
    if (locked.length > 0 && !replayed) {
      // Undo the commit itself, so the next attempt does not start from it.
      await deps.git.resetWorktree(workspace.path, inputCommit);
      const hint = pack === "implementing" ? " without a test_change request" : "";
      // Verifying changed a locked test: its own fault, not the change's. It runs again (the unanswered path); Build is not sent a finding.
      if (pack === "verifying") return merged({ ...mapped, outcome: "fail", findings: [], detail: { error: replayError ?? `modified existing test file(s): ${locked.join(", ")}`, lockedFiles: locked, runFailed: true } });
      return merged({
        ...mapped,
        outcome: "fail",
        detail: {
          error: replayError ?? `modified existing test file(s)${hint}: ${locked.join(", ")}`,
          lockedFiles: locked,
        },
        findings: locked.map((path) => ({
          path,
          line: 0,
          start_line: null,
          severity: "test",
          title: "locked test file changed",
          body:
            replayError ??
            (pack === "implementing"
              ? "A test file that exists on the repository's default branch is locked; answer kind test_change instead of editing it."
              : "A test file that exists on the repository's default branch is locked; add a new test file instead of editing this one."),
          suggestion_code: null,
          confidence: 1,
        })),
      });
    }
    // The change's scope, from the final diff: a file outside the plan that the answer did not declare, or a
    // removed test, fails the stage here, before Verify. Declared files the machine accepted become graph misses.
    if (pack === "implementing" && checks) {
      const answered = OutOfMap.safeParse(answerOf(output.answer)?.outOfMap);
      const declared = answered.success ? answered.data : [];
      try {
        const facts = await checks.finalFacts(declared);
        const builtOn = (await deps.git.stackOf(workspace.path)).branch ?? (await deps.git.defaultBranch(task.repoPath).catch(() => null));
        mapped.detail = {
          ...mapped.detail,
          scope: { facts, verdict: await checks.lastVerdict() },
          // The agent's own summary of its diff, with git's facts over it.
          // The branch the card was cut from, for the Build Report.
          // (a stacked card: its parent's branch).
          ...(builtOn ? { base: builtOn } : {}),
          diffSummary: diffSummaryOf(answerOf(output.answer)?.diffSummary, { changed: facts.changed, newDependencies: facts.newDependencies, todos: facts.todos, mapFiles: (input.plan?.map?.files ?? []).map((f) => f.path) }),
        };
        // Every issue has a severity: a blocker fails the stage (one fix pass, then a person: the pipeline counts scope reds); a should_fix or a nit
        // rides along as a finding and does not fail it.
        const issues = scopeIssues(facts, await checks.lastJudged());
        mapped.detail = { ...mapped.detail, scope: { ...(mapped.detail?.scope as object), issues } };
        const asFinding = (issue: ScopeIssue) => ({
          path: issue.path ?? "",
          line: 0,
          start_line: null,
          severity: issue.severity === "blocker" ? "scope" : issue.severity,
          title: SCOPE_TITLES[issue.kind],
          body: issue.text,
          suggestion_code: null,
          confidence: 1,
        });
        const blockers = issues.filter((i) => i.severity === "blocker");
        if (blockers.length > 0) {
          return merged({
            ...mapped,
            outcome: "fail",
            detail: { ...mapped.detail, scopeRed: true, error: `scope check failed: ${blockers.map((i) => `${SCOPE_TITLES[i.kind]}${i.path ? ` (${i.path})` : ""}`).join("; ").slice(0, 1500)}` },
            findings: blockers.map((i) => ({ ...asFinding(i), body: SCOPE_ADVICE[i.kind] ? `${i.text}. ${SCOPE_ADVICE[i.kind]}` : i.text })),
          });
        }
        const rides = issues.filter((i) => i.severity !== "blocker").map(asFinding);
        if (rides.length > 0) mapped.findings = [...(mapped.findings ?? []), ...rides];
        const accepted = declared.filter((d) => facts.changed.includes(d.path)).map((d) => d.path);
        if (accepted.length > 0 && deps.graph && task.repoPath && !writerRun) {
          await deps.graph.recordMisses(task.repoPath, { task: task.id, at: new Date().toISOString(), files: accepted }).catch((e: Error) => void context.note?.(`graph misses not recorded: ${e.message}`).catch(() => {}));
        }
      } catch (error) {
        // Fail closed: a scope that cannot be computed is an environment problem for a person, not a pass.
        const message = safe((error as Error).message).slice(0, 200);
        await context.note?.(`scope facts unavailable: ${message}`).catch(() => {});
        return merged({ ...mapped, outcome: "escalated", detail: { ...mapped.detail, envBroken: true, reason: `the scope check could not be computed: ${message}` } });
      }
    }
  }
  if (pack === "triage") {
    const answer = answerOf(output.answer);
    const list = (value: unknown, fallback: unknown[]): unknown[] => (Array.isArray(value) ? value : fallback);
    return merged({
      ...mapped,
      detail: {
        ...mapped.detail,
        // Triage hands the plan stage a record and picks where the ticket goes; the plan stage owns the plan.
        brief: typeof answer?.summary === "string" ? answer.summary : output.summary,
        outcome: typeof answer?.outcome === "string" ? answer.outcome : "plan",
        ...(answer?.record ? { record: answer.record } : {}),
        criteria: list(answer?.criteria, task.criteria),
        ...(typeof answer?.reply === "string" ? { reply: answer.reply } : {}),
        ...(typeof answer?.archiveReason === "string" ? { archiveReason: answer.archiveReason } : {}),
        ...(Array.isArray(answer?.repos) ? { repos: answer.repos.filter((r: unknown): r is string => typeof r === "string").slice(0, 10) } : {}),
      },
    });
  }
  if (pack === "plan" || pack === "plan_fast") {
    const answer = answerOf(output.answer);
    const list = (value: unknown, fallback: string[]): string[] => (Array.isArray(value) ? value.map(String) : fallback);
    const parsedSteps = z.array(AnswerStep).safeParse(answer?.steps);
    const planned = parsedSteps.success && parsedSteps.data.length > 0 ? stepsOfAnswer(parsedSteps.data) : null;
    return merged({
      ...mapped,
      detail: {
        ...mapped.detail,
        summary: typeof answer?.summary === "string" ? answer.summary : output.summary,
        brief: typeof answer?.brief === "string" ? answer.brief : typeof answer?.summary === "string" ? answer.summary : output.summary,
        criteria: list(answer?.criteria, task.criteria),
        assumptions: list(answer?.assumptions, []),
        // The v2.2 steps first: they become the slices Build, the designer and the scope check read; an answer with slices only keeps them.
        slices: planned ? planned.slices : Array.isArray(answer?.slices) ? answer.slices : [],
        ...(planned ? { steps: planned.steps } : {}),
        ...(Array.isArray(answer?.outOfScope) ? { outOfScope: list(answer.outOfScope, []) } : {}),
        ...(typeof answer?.migration === "string" ? { migration: answer.migration } : {}),
        ...(typeof answer?.changed === "string" ? { changed: safe(answer.changed).slice(0, 1000) } : {}),
        ...(Array.isArray(answer?.flags) ? { flags: list(answer.flags, []) } : {}),
        ...(typeof answer?.rollback === "string" ? { rollback: answer.rollback } : {}),
        // The fast planner refusing the lane: the plan stage plans again in full.
        ...(answer?.kind === "needs_full_plan" ? { needsFullPlan: true } : {}),
      },
    });
  }
  if (pack === "council_security" || pack === "council_second") {
    const answer = answerOf(output.answer);
    return merged({ ...mapped, detail: { ...mapped.detail, summary: typeof answer?.summary === "string" ? answer.summary : output.summary, findings: Array.isArray(answer?.findings) ? answer.findings : [] } });
  }
  if (pack === "question_council") {
    const answer = answerOf(output.answer);
    return merged({ ...mapped, detail: { ...mapped.detail, summary: output.summary, answers: Array.isArray(answer?.answers) ? answer.answers : [] } });
  }
  if (pack === "code_map") {
    const answer = answerOf(output.answer);
    return merged({ ...mapped, detail: { ...mapped.detail, summary: output.summary, ...(answer ? { map: answer } : {}) } });
  }
  if (pack === "test_design" || pack === "test_design_fast") {
    const answer = answerOf(output.answer);
    // The v2.2 scenarios (given/when/then, each tied to its criterion by id) first; an answer with v1 cases keeps them. The criteria are read with
    // the ids the designer was shown: the stored ids when the plan carries them (a gate edit leaves C1, C3), else by position (FT-010).
    const parsed = z.array(AnswerScenario).safeParse(answer?.scenarios);
    const scenarios = parsed.success && parsed.data.length > 0 ? scenariosOfAnswer(parsed.data, extra.plan?.criteria_ids?.length ? extra.plan.criteria_ids : criteriaOf(extra.plan?.criteria ?? task.criteria), extra.plan?.round ?? 1, [...everApproved(context.approvals), ...approvedScenarios(context.approvals), ...((extra.plan?.cases ?? []) as Scenario[])]) : null;
    const cases = scenarios ?? answer?.cases;
    // A narrow test change's answer says which locked scenario each one replaces (`replaces`, in the answer's order); the plan stage merges by it.
    const replaces = scenarios && parsed.success ? parsed.data.map((a) => a.replaces ?? null) : undefined;
    return merged({ ...mapped, detail: { ...mapped.detail, summary: output.summary, cases: Array.isArray(cases) ? cases : [], ...(replaces ? { replaces } : {}), ...(Array.isArray(answer?.drops) ? { drops: answer.drops } : {}) } });
  }
  return merged(mapped);
}

/** The checks the machine finds on disk, as the `CheckSpec`s Verify names them (test, lint, typecheck); none when nothing is found. */
async function detectedAsChecks(deps: AgentDeps, worktreePath: string): Promise<CheckSpec[] | undefined> {
  const found = await (deps.detect ?? detectChecksOnDisk)(worktreePath).catch(() => null);
  const specs = (["test", "lint", "typecheck"] as const).flatMap((name) => (found?.[name] ? [{ name, run: found[name]!.join(" ") }] : []));
  return specs.length > 0 ? specs : undefined;
}

/** The policy store for runners built without one (bootstrap passes the machine's). */
const sharedPolicies = new PolicyStore();

const answerOf = (answer: unknown): Record<string, unknown> | undefined =>
  answer && typeof answer === "object" ? (answer as Record<string, unknown>) : undefined;

// test_design is the plan stage (stages/plan.ts), built in bootstrap/stages.ts with the planner and the
// decisions. verifying, evidence, e2e, ci_watch and reviewing_memory are each wrapped in their own
// stage-specific runner in bootstrap/stages.ts (around the same runAgent call), so the
// blanket map below only needs the packs that are dispatched unmodified.
const AGENT_PACKS: PackId[] = ["triage", "implementing"];

/** Runners for the stages that run as packs. Every other stage stays a stub. */
export function agentRunners(deps: AgentDeps): Partial<Record<TaskState, StageRunner>> {
  return Object.fromEntries(
    AGENT_PACKS.map((pack) => [pack, (context: StageContext) => runAgent(deps, context, pack)]),
  );
}
