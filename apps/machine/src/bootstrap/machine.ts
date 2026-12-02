// Everything the machine is made of, filled in by the bootstrap modules in `build.ts`'s order. A module reads what was built before it when it runs,
// and what is built after it only inside a callback (`m.pipeline`), which is called once everything exists.
import type { DataSource } from "typeorm";

import type { PgTaskStore } from "../adapters/persistence/task-store.ts";
import type { Credentials } from "../adapters/credentials/index.ts";
import type { Area } from "../adapters/http/area.ts";
import type { Bus } from "../adapters/http/bus.ts";
import type { AppDeps } from "../adapters/http/app.ts";
import type { StreamWatcher } from "../adapters/http/watch.ts";
import type { graphifyGraph } from "../adapters/graph/graphify.ts";
import type { AccessReview } from "../application/access-review.ts";
import type { Backlog } from "../application/backlog.ts";
import type { ChangeEvidence } from "../application/change-evidence.ts";
import type { ChannelClaims } from "../application/channel-claims.ts";
import type { createIssueClassifier } from "../application/classify.ts";
import type { ConversationDrafts } from "../application/conversation-drafts.ts";
import type { DecisionLog } from "../application/decision-log.ts";
import type { DecisionTruth } from "../application/decision-truth.ts";
import type { economy as economyOver, Propose } from "../application/economy.ts";
import type { EngineBudgetWatch } from "../application/engine-gates.ts";
import type { GitCredentials } from "../adapters/git/credential-socket.ts";
import type { Fence } from "../application/fence.ts";
import type { GitHub } from "../application/github.ts";
import type { GraphWatch } from "../application/graph-watch.ts";
import type { IdempotencyStore } from "../application/idempotency.ts";
import type { IncidentJob, IncidentJobDeps } from "../application/incidents.ts";
import type { JiraTasks } from "../application/jira-tasks.ts";
import type { LearningPolicy, PackRuns } from "../application/pack-runs.ts";
import type { Pipeline } from "../application/pipeline.ts";
import type { PolicyStore } from "../application/policy.ts";
import type { StageRunner } from "../application/ports.ts";
import type { PrDesk } from "../application/pr-desk.ts";
import type { PrWatch } from "../application/pr-watch.ts";
import type { GitHubPulls } from "../application/pulls.ts";
import type { Questionnaires } from "../application/questionnaires.ts";
import type { RepoRefs } from "../application/repo-refs.ts";
import type { RepoMap } from "../application/repo-map.ts";
import type { ServiceCredentials } from "../application/service-credentials.ts";
import type { Settings } from "../application/settings.ts";
import type { SlaClocks } from "../application/sla.ts";
import type { StackDeps } from "./services.ts";
import type { Decide } from "../application/stages/check-decide.ts";
import type { RetroFacts } from "../application/stages/memory.ts";
import type { PlanDeps } from "../application/stages/plan.ts";
import type { ShipDecide } from "../application/stages/ship-fixes.ts";
import type { createSlackTriager } from "../application/stages/slack-triage-runner.ts";
import type { StubStages } from "../application/stages/stubs.ts";
import type { TriageSignalDeps } from "../application/stages/triage-signals.ts";
import type { StatusReport } from "../application/status-report.ts";
import type { ThreadReplies } from "../application/threads.ts";
import type { TicketEvents } from "../application/ticket-events.ts";
import type { TicketMachine } from "../application/ticket-machine.ts";
import type { Vulns } from "../application/vulns.ts";
import type { TaskRow } from "../domain/task.ts";
import type { Config } from "../config.ts";
import type { BudgetAlert, EvidenceContext, Task, TaskState } from "@hardness/contracts";
import type { SlackStore } from "../application/slack-store.ts";
import type { JiraArea } from "./areas/jira.ts";
import type { slackArea } from "./areas/slack.ts";
import type { ticketStores } from "./areas/tickets.ts";
import type { ProjectDirectory } from "../application/project-directory.ts";
import type { LivePorts } from "./live.ts";
import type { mcpFactory } from "./mcp.ts";
import type { DesignDecisions, RealStagesResult } from "./stages.ts";
import type { watchLaminar } from "./telemetry.ts";

/** What a test puts in place of the world outside. */
export interface Seams {
  /** What the GitHub, Jira and Slack clients call; absent, the platform's fetch. */
  fetch?: typeof fetch;
}

export interface Machine {
  config: Config;
  seams: Seams;

  // live.ts
  settings: Settings;
  serviceCredentials: ServiceCredentials;
  /** The clients behind the stable ports, and what they are built from. */
  live: LivePorts;

  /** Git's credentials by repository. */
  gitCredentials: GitCredentials;
  /** Renewed when a GitHub account changes: the pass of the ship watch or the CI watch under way writes nothing more, and the next one begins. */
  githubFence: Fence;

  /** One table of keys for every route that makes or sends something (RFC 0015). */
  idempotency: IdempotencyStore;

  // base.ts
  /** The machine's secret values as they are now, for a redactor: read at each use, so one that was just stored is known. */
  secretsNow: () => Record<string, string>;
  db: DataSource;
  policies: PolicyStore;
  telemetry: Awaited<ReturnType<typeof watchLaminar>>;
  decisionLog: DecisionLog;
  decisionTruth: DecisionTruth;
  repoKeepsTruth: (repoPath: string) => Promise<boolean>;
  learningOf: (taskId: string | undefined) => Promise<{ repo: string | null; learning: LearningPolicy }>;

  // services.ts
  github: GitHub;
  bus: Bus;
  stubs: StubStages;
  watcher: StreamWatcher;
  repoMap: RepoMap;
  factProposer: { run: Propose | null };
  economy: ReturnType<typeof economyOver>;
  graph: ReturnType<typeof graphifyGraph>;
  /** The image a repository's graph is built in; the runner's own until the stages exist. */
  graphImage: (repoPath: string, signal?: AbortSignal) => Promise<string>;
  engineSpend: PgTaskStore;
  raiseAlert: (alert: BudgetAlert) => void;
  engineBudgets: EngineBudgetWatch;
  credentials: Credentials;
  triageSignals: TriageSignalDeps;
  planDecisions: { decide: PlanDeps["decide"]; size: { decide: NonNullable<PlanDeps["size"]>["decide"]; similar?: NonNullable<PlanDeps["size"]>["similar"] }; split: { decompose: NonNullable<PlanDeps["split"]>["decompose"]; check: NonNullable<PlanDeps["split"]>["check"]; depthOf?: NonNullable<PlanDeps["split"]>["depthOf"]; via?: NonNullable<PlanDeps["split"]>["via"] } };
  designDecisions: DesignDecisions;
  buildDecisions: { decide: Decide | null; budget?: (taskId: string) => Promise<{ spent: boolean; minutesLeft: number }> };
  verifyDecisions: { decide: Decide | null; lastRed?: (taskId: string) => Promise<{ recordId: string; job: string } | null> };
  evidenceDecisions: { decide: ((context: EvidenceContext, repoPath: string | null) => Promise<Record<string, unknown>>) | null };
  shipDecisions: { decide: ShipDecide | null };
  stackDeps: StackDeps;

  // runners.ts
  stubReason: RealStagesResult["stubReason"];
  real: RealStagesResult["real"];
  checksExec: RealStagesResult["checksExec"];
  proofRig: RealStagesResult["proofRig"];
  agentDeps: RealStagesResult["agentDeps"];
  shipGateProbe: RealStagesResult["shipGateProbe"];
  runnerFor: (stage: TaskState) => StageRunner;
  retroFactsFor: (taskId: string) => Promise<RetroFacts | null>;

  // pipeline.ts
  /** What stands under the pipeline of the tickets area: the planner, the budgets and the recipes. */
  ticketStores: ReturnType<typeof ticketStores>;
  /** The planner's project of each repository: found, or made the first time a ticket or a person names the repository. */
  projectDirectory: ProjectDirectory;
  /** `host/owner/name` of a checkout; null when its origin is not on GitHub. */
  repoAddressOf: (repoPath: string) => Promise<string | null>;
  /** A repository as a client names it, and as the wire names it. */
  repoRefs: RepoRefs;
  /** The checkout of `host/owner/name`; null when the machine has none. */
  checkoutOf: (repo: string) => Promise<string | null>;
  /** Every checkout the machine knows that has an address. */
  addressedRepos: () => Promise<Array<{ path: string; repo: string }>>;
  channelClaims: ChannelClaims;
  pipeline: Pipeline;
  replies: ThreadReplies;
  jira: JiraArea;
  slaClocks: SlaClocks;

  /** A task as the API answers it, clocks and usage included. */
  serialize: (row: TaskRow) => Promise<Task>;

  // pulls.ts
  pulls: GitHubPulls;
  prDesk: PrDesk;
  prWatch: PrWatch;
  prTasks: NonNullable<AppDeps["prTasks"]>;

  // slack.ts
  slack: ReturnType<typeof slackArea>;
  slackStore: SlackStore;
  conversationDrafts: ConversationDrafts;
  triager: ReturnType<typeof createSlackTriager> | null;

  // packs.ts
  qaImageReady: boolean;
  mcpClients: ReturnType<typeof mcpFactory>;
  packRuns: PackRuns | undefined;
  classifier: ReturnType<typeof createIssueClassifier> | null;

  // tickets.ts
  jiraTasks: JiraTasks;
  backlog: Backlog;
  ticketMachine: TicketMachine;
  ticketEvents: TicketEvents;
  knownRepos: () => Promise<string[]>;

  // compliance.ts
  incidentSources: Pick<IncidentJobDeps, "sentry" | "datadog" | "jira" | "slack">;
  changeEvidence: ChangeEvidence;
  accessReview: AccessReview;
  incidentJob: IncidentJob;
  /** The questionnaire job; null until `compliance.ts` builds it (the Slack inbox reaches it). */
  questionnaireJob: Questionnaires | null;
  questionnaires: Questionnaires;
  vulns: Vulns;
  statusReport: StatusReport | null;
  compliance: NonNullable<AppDeps["compliance"]>;

  // areas/index.ts
  areas: readonly Area[];

  // loops.ts
  /** The graph watch, built with the loops; a stage with no graph asks it for a first build. */
  graphWatch: GraphWatch | null;
}

/** A machine with nothing built but its config: the modules fill it in, in order. */
export function newMachine(config: Config, seams: Seams = {}): Machine {
  return { config, seams, graphImage: async () => config.runnerImage, areas: [], graphWatch: null, questionnaireJob: null } as Partial<Machine> as Machine;
}
