// Everything the machine is made of, filled in by the bootstrap modules in `build.ts`'s order. A module reads what was built before it when it runs,
// and what is built after it only inside a callback (`m.pipeline`), which is called once everything exists.
import type { DataSource } from "typeorm";

import type { PgTaskStore } from "../../../../packages/adapters/src/persistence/tasks/task-store.ts";
import type { Credentials } from "../../../../packages/adapters/src/credentials/index.ts";
import type { Area } from "../../../../packages/adapters/src/http/area.ts";
import type { Bus } from "../../../../packages/adapters/src/http/bus.ts";
import type { AppDeps } from "../../../../packages/adapters/src/http/app.ts";
import type { StreamWatcher } from "../../../../packages/adapters/src/http/watch.ts";
import type { graphifyGraph } from "../../../../packages/adapters/src/graph/graphify.ts";
import type { AccessReview } from "../../../../packages/application/src/compliance/access-review.ts";
import type { Backlog } from "../../../../packages/application/src/tickets/backlog.ts";
import type { ChangeEvidence } from "../../../../packages/application/src/compliance/change-evidence.ts";
import type { ChannelClaims } from "../../../../packages/application/src/slack/channel-claims.ts";
import type { createIssueClassifier } from "../../../../packages/application/src/agents/classify.ts";
import type { ConversationDrafts } from "../../../../packages/application/src/slack/conversation-drafts.ts";
import type { DecisionLog } from "../../../../packages/application/src/agents/decision-log.ts";
import type { DecisionTruth } from "../../../../packages/application/src/agents/decision-truth.ts";
import type { economy as economyOver, Propose } from "../../../../packages/application/src/economy/economy.ts";
import type { EngineBudgetWatch } from "../../../../packages/application/src/agents/engine-gates.ts";
import type { GitCredentials } from "../../../../packages/adapters/src/git/credential-socket.ts";
import type { Fence } from "../../../../packages/application/src/ops/fence.ts";
import type { GitHub } from "../../../../packages/application/src/shared/github.ts";
import type { GraphWatch } from "../../../../packages/application/src/graph/graph-watch.ts";
import type { IdempotencyStore } from "../../../../packages/application/src/ops/idempotency.ts";
import type { IncidentJob, IncidentJobDeps } from "../../../../packages/application/src/compliance/incidents.ts";
import type { JiraTasks } from "../../../../packages/application/src/jira/jira-tasks.ts";
import type { LearningPolicy, PackRuns } from "../../../../packages/application/src/agents/pack-runs.ts";
import type { Pipeline } from "../../../../packages/application/src/pipeline/pipeline.ts";
import type { PolicyStore } from "../../../../packages/application/src/projects/policy.ts";
import type { StageRunner } from "../../../../packages/application/src/shared/ports.ts";
import type { PrDesk } from "../../../../packages/application/src/github/pr-desk.ts";
import type { PrWatch } from "../../../../packages/application/src/github/pr-watch.ts";
import type { GitHubPulls } from "../../../../packages/application/src/github/pulls.ts";
import type { Questionnaires } from "../../../../packages/application/src/compliance/questionnaires.ts";
import type { RepoRefs } from "../../../../packages/application/src/projects/repo-refs.ts";
import type { RepoMap } from "../../../../packages/application/src/projects/repo-map.ts";
import type { ServiceCredentials } from "../../../../packages/application/src/projects/service-credentials.ts";
import type { Settings } from "../../../../packages/application/src/projects/settings.ts";
import type { SlaClocks } from "../../../../packages/application/src/inbox/sla.ts";
import type { StackDeps } from "./services.ts";
import type { Decide } from "../../../../packages/application/src/verify/stages/check-decide.ts";
import type { RetroFacts } from "../../../../packages/application/src/pipeline/stages/memory.ts";
import type { PlanDeps } from "../../../../packages/application/src/planning/stages/plan.ts";
import type { ShipDecide } from "../../../../packages/application/src/ship/stages/ship-fixes.ts";
import type { createSlackTriager } from "../../../../packages/application/src/slack/stages/slack-triage-runner.ts";
import type { StubStages } from "../../../../packages/application/src/pipeline/stages/stubs.ts";
import type { TriageSignalDeps } from "../../../../packages/application/src/planning/stages/triage-signals.ts";
import type { StatusReport } from "../../../../packages/application/src/compliance/status-report.ts";
import type { ThreadReplies } from "../../../../packages/application/src/slack/threads.ts";
import type { TicketEvents } from "../../../../packages/application/src/tickets/ticket-events.ts";
import type { TicketMachine } from "../../../../packages/application/src/tickets/ticket-machine.ts";
import type { Vulns } from "../../../../packages/application/src/compliance/vulns.ts";
import type { TaskRow } from "../../../../packages/domain/src/tasks/task.ts";
import type { Config } from "../config.ts";
import type { BudgetAlert, EvidenceContext, Task, TaskState } from "@hardness/contracts";
import type { SlackStore } from "../../../../packages/application/src/slack/slack-store.ts";
import type { JiraArea } from "./areas/jira.ts";
import type { slackArea } from "./areas/slack.ts";
import type { ticketStores } from "./areas/tickets.ts";
import type { ProjectDirectory } from "../../../../packages/application/src/projects/project-directory.ts";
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
