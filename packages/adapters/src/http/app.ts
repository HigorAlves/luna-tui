// The machine's HTTP API: commands for the board, and a Server-Sent Events stream of
// updates. Shapes are defined in @hardness/contracts.
import type { ApiError, PrAction, PullRequest, TaskDiff, TaskSla, ShipView, RepoHealth } from "@hardness/contracts";
import type { MachinePolicy } from "@hardness/contracts";
import type { EconomyConfig } from "@hardness/contracts";
import type { Hono } from "hono";
import type { Economy } from "@hardness/application/economy";
import type { TracingStatus } from "@hardness/application/agents";
import { type Backlog, BacklogItemNotFoundError, NotSchedulableError } from "@hardness/application/tickets";
import type { ChangeEvidence } from "@hardness/application/compliance";
import type { AccessReview } from "@hardness/application/compliance";
import type { StatusReport } from "@hardness/application/compliance";
import type { IncidentJob } from "@hardness/application/compliance";
import type { Questionnaires } from "@hardness/application/compliance";
import type { Vulns } from "@hardness/application/compliance";
import type { ReleaseNotes } from "@hardness/application/compliance";
import { type ComplianceDrafts, type CompliancePublisher, DraftNeedsRepoError, DraftNotFoundError, DraftRefusedError, DraftStatusError, StaleDraftError } from "@hardness/application/compliance";
import { HeldSafetyError, NotHeldError, NotScreenedError, SafetyChangedError, type TicketMachine, type TicketScreen, TicketNotFound, TicketRefusal } from "@hardness/application/tickets";
import type { DataSource } from "typeorm";
import { ZodError, z } from "zod";
import { PgTaskStore } from "@adapters/persistence/tasks/task-store.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import { EngineBudgetWatch } from "@hardness/application/agents";
import { machineCredentials } from "@adapters/credentials/index.ts";
import { type Credentials } from "@hardness/application/shared";
import { TransitionError } from "@hardness/domain/tasks";
import { type RepoSignals, noRepoSignals } from "@hardness/application/projects";
import { type ConfigProofs, ConfigProofError } from "@hardness/application/projects";
import type { Watcher } from "@hardness/application/shared";
import { ApproverRequiredError, ConfigRebuildError, CoverageGapsError, RerouteChoiceError, IdempotencyConflictError, InvalidEscalationReasonError, NoEscalationToCorrectError, NoGateToHoldError, MergeError, DedupAnswerError, UnknownRepositoryError, NoCasesToEditError, NoContextGateError, NoPlanToEditError, NoQuestionsToPostError, NotRestorableError, NotWatchingError, OutsideApproverRequiredError, PlanApprovedError, type Pipeline, QuestionsCarrySecretError, RecordNotEditableError, RejectNotAllowedError, ReviewEditError, StaleGateError, RepoPathLockedError, SplitAutoApprovalError, SplitChangedError, SplitNotValidError, SameApproverError, SourceImmutableError, StageStartedError, TaskBusyError, TaskNotFoundError, FindingNotFoundError, NoEvidenceError, NotReleaseOwnerError, WorktreeUnpushedError } from "@hardness/application/pipeline";
import { NoFileError, NoWorktreeError } from "@adapters/git/diff.ts";
import { ForkError, NoCheckoutError, OwnPrError, PrBusyError } from "@hardness/application/github";
import { CloneError, NoPullError, NotReadyError, type PullsPort, NotYoursError } from "@hardness/application/github";
import { type McpApi, mcpCallbackRouter, mcpRoutes } from "./mcp.ts";
import type { PolicyStore } from "@hardness/application/projects";
import { AlreadyTaskError, BadRelationError, BuiltinWatchError, NoItemError, NoWatchError, BadTaskRepoError, NothingToUndoError, SentNotRecordedError, SlackRefusedError, type SlackInboxPort } from "@hardness/application/slack";
import { UnknownWorkspaceError, WorkspaceUnknownError, WorkspaceMismatchError, WorkspaceRequiredError } from "@hardness/application/slack";
import { FencedError } from "@hardness/application/ops";
import { NoSlackTokenError, SlackError, SlackUnknownError } from "@hardness/application/slack";
import { NoJiraTokenError } from "@hardness/application/jira";
import { AlreadyLinkedElsewhereError, AlreadyLinkedError, HasWorktreeError, type JiraTasksPort, NoIssueError, NoProjectError, NotchTaskError } from "@hardness/application/jira";
import type { StubStages } from "@hardness/application/pipeline";
import { type ApiAccess, DEFAULT_PORT, guard } from "./access.ts";
import type { IdempotencyStore } from "@hardness/application/ops";
import type { Area } from "./area.ts";
import { EngineNotAllowedError, NotOnDemandError, type PackRunsPort, QueueFullError, RunAbortedError, RunEngineBudgetError, RunEngineDisabledError, RunFailedError, RunNoCredentialError, RunOverBudgetError, RunRateLimitedError } from "@hardness/application/agents";
import type { Bus } from "./bus.ts";
import { toTask } from "./serialize.ts";
import { LivePr } from "@hardness/application/github";
import { swaggerUI } from "@hono/swagger-ui";
import { HTTPException } from "hono/http-exception";
import { conformanceOn, responseConformance, violations } from "./openapi/conformance.ts";
import { createOpenApiRouter } from "./openapi/router.ts";
import { HttpProblem, problemOf } from "./problem.ts";
import { BadRequest, CLIENT_CLOSED, body, fail, githubRefusal, type RouteDeps } from "./routes/kit.ts";
import { CORE_ROUTES } from "./routes/index.ts";
import { GitHubError } from "@hardness/application/shared";
import { OutsideReposError, type PrDeskPort, PushFailedError } from "@hardness/application/github";

export type { ApiAccess } from "./access.ts";

/** What `GET /docs` says above the routes. */
const OPENAPI_DESCRIPTION = [
  "The machine's HTTP API: what the Luna TUI board, Luna Notch and scripts call. Every route but `/openapi.json` and `/docs` needs the machine's token: press **Authorize** and paste it (`MACHINE_API_TOKEN`, else `~/.config/hardness/machine-api-token`).",
  "",
  "Live updates come from `GET /events` (Server-Sent Events). Errors are `{ error, message }` with a stable `error` code.",
].join("\n");
const DEFAULT_ACCESS: ApiAccess = { host: "127.0.0.1", port: DEFAULT_PORT, token: null };

export interface AppDeps {
  /** Each repository's image and graph health for `GET /repos`; absent, the list is empty. */
  repoHealth?: () => Promise<RepoHealth[]>;
  /** Approves a base for a repository (refused unless it is the one in the repository's luna.yaml on the user's checkout); absent, `POST /repos/base/approve` is absent. */
  approveBase?: (repo: string, base: string) => Promise<{ ok: true } | { ok: false; reason: string }>;
  /** The token economy (RFC 0007) with the repositories the machine knows and each one's `economy` policy; absent (`MACHINE_ECONOMY=off`), the `/economy` routes and the metrics' `economy` are absent. */
  economy?: { port: Economy; knownRepos: () => Promise<string[]>; configOf: (repo: string) => Promise<EconomyConfig> };
  db: DataSource;
  pipeline: Pipeline;
  bus: Bus;
  /** The shared backlog; without it the `/backlog` routes are absent. */
  backlog?: Backlog;
  /** The Ticket Machine; without it the `/tickets` routes are absent. */
  tickets?: TicketMachine;
  /** The manager's drafts (RFC 0008): the store, the publisher an approve goes through, the monthly evidence job, the quarterly access review, the incidents and the `owner/name` of every repo the machine knows. Without it the `/compliance` routes answer 503. */
  compliance?: { drafts: ComplianceDrafts; publisher: CompliancePublisher; evidence: Pick<ChangeEvidence, "buildMonth">; repos: () => Promise<string[]>; access?: Pick<AccessReview, "orgs" | "buildQuarter">; incidents: Pick<IncidentJob, "list">; vulns?: Pick<Vulns, "list">; releaseNotes?: Pick<ReleaseNotes, "draft">; questionnaires?: Pick<Questionnaires, "rerun">; status?: Pick<StatusReport, "build"> };
  /** Closes a task's herdr watch tab when it is deleted; closing it on `closed` is main.ts's job. */
  watcher?: Watcher;
  /** Enables `POST /dev/stubs` when the stub stages are in use. */
  stubs?: StubStages;
  /** The PR inbox's poller; without it the `/github/*` routes are absent. */
  pulls?: PullsPort;
  /** One PR on demand (detail, ready, lookup, search, push and open); absent, those routes answer 404. */
  prDesk?: PrDeskPort;
  /** The repositories folder mounted into the machine, said on `/health` for a client's clone and push. */
  reposDir?: string;
  /** Turns an action on a PR into a running PR task; without it `POST .../actions` is absent. */
  prTasks?: { dispatch(pr: PullRequest, action: PrAction, options?: { release?: boolean }): Promise<TaskRow> };
  /** The task branch's diff from its worktree; without it `GET /tasks/:id/diff` is absent. */
  taskDiff?: (worktreePath: string, repoPath: string | null, file?: string) => Promise<TaskDiff>;
  /** The Slack inbox; without it the `/slack/*` routes are absent. */
  slack?: SlackInboxPort;
  /** The MCP servers' status and login (RFC 0013); without it the `/mcp` routes are absent. */
  mcp?: McpApi;
  /** The design routes (RFC 0013): each repo's policy (its `design` section and QA targets), and whether the QA image is built. Without `policies` no repo has a design section or QA target. */
  policies?: Pick<PolicyStore, "for">;
  qaImage?: boolean;
  /** Jira by hand (link, unlink, create, search, status); without it the `/jira/*` and `/tasks/:id/jira*` routes are absent. */
  jira?: JiraTasksPort;
  /** The ticket's SLA clocks, computed when a task is answered or published; without it every task shows `sla: null`. */
  sla?: (task: TaskRow) => Promise<TaskSla | null>;
  /** The watched PR's checklist and clocks for `GET /tasks/:id`; without it `ship` is null. */
  shipView?: (taskId: string) => Promise<ShipView | null>;
  /** The same for a whole list at once (`GET /tasks`); falls back to `sla` per task. */
  slaAll?: (tasks: TaskRow[]) => Promise<Map<string, TaskSla | null>>;
  /** Whether this machine has each engine's credential, for `GET /engines`; defaults to the machine's own. */
  credentials?: Pick<Credentials, "check">;
  /** The monthly caps per engine, for `GET /engines`' spend and budget; defaults to no caps over the database's spend. */
  engineBudgets?: Pick<EngineBudgetWatch, "standings">;
  /** Who may call (see access.ts); defaults to a loopback machine on the default port with no token. */
  access?: ApiAccess;
  /** Packs on demand (`POST /runs`); without it (MACHINE_AGENTS=off) the route answers 503 `agents_off`. */
  runs?: PackRunsPort;
  /** The ticket safety screen. A `POST /runs` that carries a `ticket`, and does not run the `ticket_safety` pack, is screened first. When it is absent, nothing is screened. */
  screen?: TicketScreen;
  /** Proofs of a repository's own luna.yaml for the setup skill; without it (no sandbox) `POST /repos/config/prove` answers 503. */
  configProofs?: ConfigProofs;
  /** The repo's own run signals for `POST /repos/proposals`; defaults to none, so no proposal is made until an adapter backs it. */
  repoSignals?: RepoSignals;
  /** Every checkout the machine knows, for `POST /repos/proposals`; without it no repo is known and the route answers 404 `unknown_repo`. */
  knownRepos?: () => Promise<string[]>;
  /** The repos `POST /ticket-chat` may let the planner read: the repo map, the links made through `POST /github/clone` and the GitHub checkouts, never a task's `repoPath`. Anyone who can call the API can add a link, so this is not a privilege boundary. Without it the route answers 404 `unknown_repo` for every repo. */
  chatRepos?: () => Promise<string[]>;
  /** What time it is for `POST /repos/proposals` (its signal, decline and evidence windows); tests inject one. Defaults to the system clock. */
  clock?: () => Date;
  /** What keeps the machine from doing its job (`readinessProblems`), read on each `GET /health`; absent, `/health` is always ok. */
  problems?: () => Promise<string[]> | string[];
  /** The machine's sandbox policy in force (`sandbox.yaml`), shown on `GET /health`; absent, not shown. */
  sandboxPolicy?: MachinePolicy;
  /** Whether the engine relay, and so the egress proxy, is on. The stage guard needs it. Absent counts as on. */
  engineRelay?: boolean;
  /** Whether runs are being traced and why not, shown on `GET /health` (never a problem there); absent, not shown. */
  tracing?: () => TracingStatus;
  /** What a person should know, shown on `GET /health`; it never changes its status. */
  notes?: () => string[];
  /** What `GET /health` says of this backend: the database's identity (left out while it cannot be read) and the version; absent, neither is shown. */
  about?: () => Promise<{ instanceId?: string; version: string }>;
  /** The checkout of `host/owner/name` or `owner/name`; null for a path and for a name the machine does not know. Absent, only paths are taken. */
  resolveRepo?: (given: string) => Promise<string | null>;
  /** The one table of keys, for the core routes that take an optional `Idempotency-Key`; absent, they take none. */
  idempotency?: IdempotencyStore;
  /** The areas of RFC 0015 (`bootstrap/areas`), mounted after the core routes in this order; absent, none. */
  areas?: readonly Area[];
}

export function createApp({ repoHealth, approveBase, economy, db, pipeline, bus, backlog, tickets, compliance, watcher, stubs, pulls, prDesk, reposDir, prTasks, taskDiff, slack, jira, sla, slaAll, shipView, credentials = machineCredentials(), engineBudgets, access = DEFAULT_ACCESS, runs, screen, configProofs, repoSignals = noRepoSignals(), knownRepos = async () => [], chatRepos = async () => [], clock = () => new Date(), problems: problemsOf, sandboxPolicy, engineRelay = true, tracing, mcp, policies, qaImage = false, areas = [], about, notes, idempotency, resolveRepo }: AppDeps): Hono {
  const app = createOpenApiRouter();
  // In the machine's tests every answer is held to the document (openapi/conformance.ts); first, so it sees the door's answers too.
  if (conformanceOn()) app.use(responseConformance(app, (violation) => violations.push(violation)));
  engineBudgets ??= new EngineBudgetWatch({ budgets: {}, spend: new PgTaskStore(db), onAlert: () => {} });
  // The OAuth callback is the one route a browser reaches with no token; it takes only a login this machine started.
  if (mcp) app.route("/", mcpCallbackRouter(mcp));
  app.use(guard(access));
  if (mcp) app.route("/", mcpRoutes(mcp));
  /** A task row as the board reads it, clocks included. */
  const serialize = async (row: TaskRow, usage: { spentUsd: number; workedMs: number } | null = null) =>
    toTask(row, usage, sla ? await sla(row) : null, await pipeline.glance(row.id), pipeline.budgetOf(row));

  app.onError((error, c) => {
    for (const area of areas) {
      const answer = area.onError?.(error, c);
      if (answer) return answer;
    }
    if (error instanceof HttpProblem) return problemOf(c, error);
    if (error instanceof TaskNotFoundError) return fail(c, 404, "not_found", error.message);
    if (error instanceof TransitionError) return fail(c, 409, "invalid_transition", error.message);
    if (error instanceof ConfigRebuildError) return fail(c, 409, "config_changed", error.message);
    if (error instanceof TaskBusyError) return fail(c, 409, "task_busy", error.message);
    if (error instanceof NotWatchingError) return fail(c, 409, "not_watching", error.message);
    if (error instanceof NotRestorableError) return fail(c, 409, "not_restorable", error.message);
    if (error instanceof WorktreeUnpushedError) return fail(c, 409, "unpushed_commits", error.message);
    if (error instanceof IdempotencyConflictError) return c.json<ApiError>({ error: "idempotency_conflict", message: error.message, taskId: error.taskId }, 409);
    if (error instanceof ReviewEditError) return fail(c, error.code === "no_review_to_edit" ? 409 : 400, error.code, error.message);
    if (error instanceof StaleGateError) return fail(c, 409, "stale_gate", error.message);
    if (error instanceof StaleDraftError) return fail(c, 409, "stale_draft", error.message);
    if (error instanceof DraftStatusError) return fail(c, 409, "draft_not_waiting", error.message);
    if (error instanceof DraftNotFoundError) return fail(c, 404, "not_found", error.message);
    if (error instanceof DraftRefusedError) return fail(c, 422, "secret", error.message);
    if (error instanceof DraftNeedsRepoError) return fail(c, 422, "needs_repository", error.message);
    if (error instanceof TicketNotFound) return fail(c, 404, "not_found", error.message);
    // A refusal that is a safety hold keeps its own code. It is a subclass of `TicketRefusal`, so the code asks for it first.
    if (error instanceof HeldSafetyError) return fail(c, 409, "held_safety", error.message, error.reason ? { reason: error.reason } : {});
    if (error instanceof NotHeldError) return fail(c, 409, "not_held", error.message);
    if (error instanceof NotScreenedError) return fail(c, 409, "not_screened", error.message);
    if (error instanceof SafetyChangedError) return fail(c, 409, "safety_changed", error.message);
    if (error instanceof TicketRefusal) return fail(c, 409, "ticket_refused", error.message);
    if (error instanceof BacklogItemNotFoundError) return fail(c, 404, "not_found", error.message);
    if (error instanceof NotSchedulableError) return fail(c, 409, "not_schedulable", error.message, { blockedBy: error.blockedBy });
    if (error instanceof UnknownRepositoryError) return fail(c, 400, "unknown_repository", error.message);
    if (error instanceof DedupAnswerError) return fail(c, 400, "invalid_candidate", error.message);
    if (error instanceof MergeError) return fail(c, 409, "cannot_merge", error.message);
    if (error instanceof NoContextGateError) return fail(c, 409, "no_context_gate", error.message);
    if (error instanceof NoPlanToEditError) return fail(c, 409, "no_plan", error.message);
    if (error instanceof FindingNotFoundError) return fail(c, 404, "not_found", error.message);
    if (error instanceof NoEvidenceError) return fail(c, 409, "no_evidence", error.message);
    if (error instanceof NoQuestionsToPostError) return fail(c, 409, "no_questions", error.message);
    if (error instanceof QuestionsCarrySecretError) return fail(c, 409, "secret", error.message);
    if (error instanceof RecordNotEditableError) return fail(c, 409, "record_locked", error.message);
    if (error instanceof NoCasesToEditError) return fail(c, 409, "no_cases", error.message);
    if (error instanceof NoEscalationToCorrectError || error instanceof NoGateToHoldError) return fail(c, 409, "no_escalation", error.message);
    if (error instanceof InvalidEscalationReasonError) return fail(c, 400, "invalid_reason", error.message);
    if (error instanceof ApproverRequiredError) return fail(c, 400, "approver_required", error.message);
    if (error instanceof SameApproverError) return fail(c, 409, "same_approver", error.message);
    if (error instanceof NotReleaseOwnerError) return fail(c, 409, "not_release_owner", error.message);
    if (error instanceof OutsideApproverRequiredError) return fail(c, 409, "outside_approver_required", error.message);
    if (error instanceof CoverageGapsError) return fail(c, 409, "coverage_gaps", error.message, { gaps: error.gaps });
    if (error instanceof RerouteChoiceError) return fail(c, 409, "reroute_choice", error.message, { choices: error.choices });
    if (error instanceof PlanApprovedError) return fail(c, 409, "plan_approved", error.message);
    if (error instanceof RejectNotAllowedError) return fail(c, 409, "reject_not_allowed", error.message);
    if (error instanceof SplitChangedError) return fail(c, 409, "split_changed", error.message);
    if (error instanceof SplitAutoApprovalError) return fail(c, 409, "split_needs_a_person", error.message);
    if (error instanceof SplitNotValidError) return fail(c, 409, "split_not_valid", error.message);
    if (error instanceof StageStartedError) return fail(c, 409, "stage_started", error.message);
    if (error instanceof SourceImmutableError) return fail(c, 400, "source_immutable", error.message);
    if (error instanceof RepoPathLockedError) return fail(c, 409, "has_worktree", error.message);
    if (error instanceof NoWorktreeError) return fail(c, 404, "no_worktree", error.message);
    if (error instanceof NoFileError) return fail(c, 404, "no_file", error.message);
    if (error instanceof NotReadyError) return fail(c, 409, "not_ready", error.message);
    if (error instanceof NoPullError) return fail(c, 404, "no_pull", error.message);
    if (error instanceof NotYoursError) return fail(c, 409, "not_yours", error.message);
    if (error instanceof PrBusyError) return fail(c, 409, "pr_busy", error.message);
    if (error instanceof NoCheckoutError) return fail(c, 409, "no_checkout", error.message);
    if (error instanceof ForkError) return fail(c, 409, "fork", error.message);
    if (error instanceof OwnPrError) return fail(c, 409, "own_pr", error.message);
    if (error instanceof CloneError) return fail(c, 400, "invalid_request", error.message);
    if (error instanceof OutsideReposError) return fail(c, 400, "outside_repos", error.message);
    if (error instanceof PushFailedError) return fail(c, 422, "push_failed", error.message);
    if (error instanceof GitHubError && (error.status !== undefined || error.graphqlType !== undefined)) return githubRefusal(c, error);
    if (error instanceof SlackRefusedError) return fail(c, 409, "slack_refused", error.message);
    if (error instanceof BadRelationError) return fail(c, 400, "invalid_request", error.message);
    if (error instanceof NoItemError) return fail(c, 404, "no_item", error.message);
    if (error instanceof NoWatchError) return fail(c, 404, "no_watch", error.message);
    if (error instanceof WorkspaceUnknownError) return fail(c, 409, "workspace_unknown", error.message);
    if (error instanceof WorkspaceRequiredError) return fail(c, 409, "workspace_required", error.message);
    if (error instanceof UnknownWorkspaceError) return fail(c, 404, "no_workspace", error.message);
    if (error instanceof WorkspaceMismatchError) return fail(c, 400, "workspace_mismatch", error.message);
    if (error instanceof NothingToUndoError) return fail(c, 409, "nothing_to_undo", error.message);
    if (error instanceof NoSlackTokenError) return fail(c, 409, "no_token", error.message);
    // The status says what may have happened, and with it what an `Idempotency-Key` keeps: a 4xx did nothing, a 502 may have.
    if (error instanceof SentNotRecordedError) return fail(c, 502, "sent_not_recorded", error.message);
    if (error instanceof SlackUnknownError) return fail(c, 502, "slack_unknown", error.message);
    if (error instanceof FencedError && c.req.path.startsWith("/slack/")) return fail(c, 409, "credential_changed", "the workspace's credential changed meanwhile, so nothing was sent; try again");
    if (error instanceof BadTaskRepoError) return fail(c, 400, "invalid_request", error.message);
    if (error instanceof SlackError && c.req.path.startsWith("/slack/")) return /rate ?limit/i.test(error.message) ? fail(c, 429, "slack_rate_limited", error.message) : fail(c, 409, "slack_failed", error.message);
    if (error instanceof AlreadyTaskError) return fail(c, 409, "already_task", error.message);
    if (error instanceof BuiltinWatchError) return fail(c, 409, "builtin", error.message);
    if (error instanceof NoJiraTokenError) return fail(c, 409, "no_token", error.message);
    if (error instanceof NoIssueError) return fail(c, 404, "no_issue", error.message);
    if (error instanceof AlreadyLinkedElsewhereError) return fail(c, 409, "already_linked_elsewhere", error.message);
    if (error instanceof HasWorktreeError) return fail(c, 409, "has_worktree", error.message);
    if (error instanceof AlreadyLinkedError) return fail(c, 409, "already_linked", error.message);
    if (error instanceof NoProjectError) return fail(c, 409, "no_project", error.message);
    if (error instanceof NotchTaskError) return fail(c, 409, "notch_task", error.message);
    if (error instanceof NotOnDemandError) return fail(c, 400, "not_on_demand", error.message);
    if (error instanceof EngineNotAllowedError) return fail(c, 400, "engine_not_allowed", error.message);
    if (error instanceof RunNoCredentialError) return fail(c, 409, "no_credential", error.message);
    if (error instanceof RunEngineDisabledError) return fail(c, 409, "runtime_disabled", error.message);
    if (error instanceof RunEngineBudgetError) return fail(c, 409, "budget", error.message);
    if (error instanceof RunRateLimitedError) return fail(c, 429, "rate_limited", error.message, { resetsAt: error.resetsAt });
    if (error instanceof RunFailedError) return fail(c, 422, "run_failed", error.message);
    if (error instanceof QueueFullError) return fail(c, 429, "queue_full", error.message);
    if (error instanceof RunOverBudgetError) return fail(c, 429, "budget", error.message);
    if (error instanceof RunAbortedError) return fail(c, CLIENT_CLOSED, "client_closed", error.message);
    // A route's validator could not read the body as JSON (an OpenAPI route's `jsonBody`): the same 400 `body()` gave.
    if (error instanceof HTTPException && error.status === 400) return fail(c, 400, "invalid_request", "body must be JSON");
    if (error instanceof ZodError) return fail(c, 400, "invalid_request", z.prettifyError(error));
    if (error instanceof BadRequest) return fail(c, 400, "invalid_request", error.message);
    if (error instanceof ConfigProofError) return fail(c, 400, "invalid_request", error.message);
    console.error(error);
    return fail(c, 500, "internal", error.message);
  });

  const livePr = new LivePr(prDesk ? { facts: (repo, number) => prDesk.light(repo, number), lookup: (repo, branch) => prDesk.lookup(repo, branch) } : undefined);
  const deps: RouteDeps = { repoHealth, approveBase, economy, db, pipeline, bus, backlog, tickets, compliance, watcher, stubs, pulls, prDesk, reposDir, prTasks, taskDiff, slack, jira, sla, slaAll, shipView, credentials, engineBudgets, runs, screen, configProofs, repoSignals, knownRepos, chatRepos, clock, problemsOf, sandboxPolicy, engineRelay, tracing, mcp, policies, qaImage, about, notes, idempotency, resolveRepo, serialize, livePr };
  for (const routes of CORE_ROUTES) app.route("/", routes(deps));
  for (const area of areas) if (area.routes) app.route("/", area.routes);

  // The API's own description, as workbench serves it: the OpenAPI 3.1 document every route's schemas build, and Swagger UI on it.
  // Both are read without the token (access.ts); a call made from Swagger carries it (Authorize).
  app.openAPIRegistry.registerComponent("securitySchemes", "bearerAuth", { type: "http", scheme: "bearer", description: "MACHINE_API_TOKEN, else ~/.config/hardness/machine-api-token" });
  app.get("/openapi.json", (c) => {
    const host = c.req.header("host") ?? `127.0.0.1:${access.publicPort ?? access.port}`;
    return c.json(
      app.getOpenAPI31Document({
        openapi: "3.1.0",
        info: { title: "Luna machine API", version: "1", description: OPENAPI_DESCRIPTION },
        servers: [{ url: `http://${host}`, description: "this machine" }],
        security: [{ bearerAuth: [] }],
      }),
    );
  });
  app.get("/docs", swaggerUI({ url: "/openapi.json", persistAuthorization: true }));

  return app;
}
