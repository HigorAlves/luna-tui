// Everything the machine is made of, filled in by the bootstrap modules in `build.ts`'s order. A module reads what was built before it when it runs,
// and what is built after it only inside a callback (`m.pipeline`), which is called once everything exists.
import type { DataSource } from "typeorm";

import type { PgTaskStore } from "@hardness/adapters/persistence";
import type { Credentials } from "@hardness/application/shared";
import type { Area } from "@hardness/adapters/http";
import type { Bus } from "@hardness/adapters/http";
import type { AppDeps, GuardJudgeServer } from "@hardness/adapters/http";
import type { GuardJudge } from "@hardness/application/sandbox";
import type { AgentDeps } from "@hardness/application/build";
import type { graphifyGraph } from "@hardness/adapters/graph";
import type { AccessReview } from "@hardness/application/compliance";
import type { Backlog } from "@hardness/application/tickets";
import type { ChangeEvidence } from "@hardness/application/compliance";
import type { ChannelClaims } from "@hardness/application/slack";
import type { createIssueClassifier } from "@hardness/application/agents";
import type { ConversationDrafts } from "@hardness/application/slack";
import type { DecisionLog } from "@hardness/application/agents";
import type { DecisionTruth } from "@hardness/application/agents";
import type { economy as economyOver, Propose } from "@hardness/application/economy";
import type { EngineBudgetWatch } from "@hardness/application/agents";
import type { GitCredentials } from "@hardness/adapters/git";
import type { Fence } from "@hardness/application/ops";
import type { GitHub } from "@hardness/application/shared";
import type { GraphWatch } from "@hardness/application/graph";
import type { IdempotencyStore } from "@hardness/application/ops";
import type { IncidentJob, IncidentJobDeps } from "@hardness/application/compliance";
import type { JiraTasks } from "@hardness/application/jira";
import type { LearningPolicy, PackRuns } from "@hardness/application/agents";
import type { Pipeline } from "@hardness/application/pipeline";
import type { PolicyStore } from "@hardness/application/projects";
import type { StageRunner } from "@hardness/application/shared";
import type { PrDesk } from "@hardness/application/github";
import type { PrWatch } from "@hardness/application/github";
import type { GitHubPulls } from "@hardness/application/github";
import type { Questionnaires } from "@hardness/application/compliance";
import type { RepoRefs } from "@hardness/application/projects";
import type { RepoMap } from "@hardness/application/projects";
import type { ServiceCredentials } from "@hardness/application/projects";
import type { Settings } from "@hardness/application/projects";
import type { SlaClocks } from "@hardness/application/inbox";
import type { StackDeps } from "./services.ts";
import type { Decide } from "@hardness/application/verify";
import type { RetroFacts } from "@hardness/application/pipeline";
import type { PlanDeps } from "@hardness/application/planning";
import type { ShipDecide } from "@hardness/application/ship";
import type { createSlackTriager } from "@hardness/application/slack";
import type { StubStages } from "@hardness/application/pipeline";
import type { TriageSignalDeps } from "@hardness/application/planning";
import type { StatusReport } from "@hardness/application/compliance";
import type { ThreadReplies } from "@hardness/application/slack";
import type { TicketEvents } from "@hardness/application/tickets";
import type { TicketMachine, TicketScreen } from "@hardness/application/tickets";
import type { Vulns } from "@hardness/application/compliance";
import type { TaskRow } from "@hardness/domain/tasks";
import type { Config } from "../config.ts";
import type { BudgetAlert, CredentialOwner, EvidenceContext, Task, TaskState } from "@hardness/contracts";
import type { SlackStore } from "@hardness/application/slack";
import type { JiraArea } from "./areas/jira.ts";
import type { slackArea } from "./areas/slack.ts";
import type { ticketStores } from "./areas/tickets.ts";
import type { ProjectDirectory } from "@hardness/application/projects";
import type { LivePorts } from "./live.ts";
import type { mcpFactory } from "./mcp.ts";
import type { DesignDecisions, RealStagesResult } from "./stages.ts";
import type { watchLaminar } from "./telemetry.ts";

/** What a test puts in place of the world outside. */
/** What the stage guards' judge is made of. A run gets only `facade`, and the listener below binds `current` and `server` late. */
export interface GuardJudgeLink {
  current: GuardJudge | null;
  server: GuardJudgeServer | null;
  facade: NonNullable<AgentDeps["guardJudge"]>;
}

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
  planDecisions: { decide: PlanDeps["decide"]; size: { decide: NonNullable<PlanDeps["size"]>["decide"]; similar?: NonNullable<PlanDeps["size"]>["similar"] }; split: { decompose: NonNullable<PlanDeps["split"]>["decompose"]; check: NonNullable<PlanDeps["split"]>["check"]; depthOf?: NonNullable<PlanDeps["split"]>["depthOf"]; via?: NonNullable<PlanDeps["split"]>["via"] }; repos?: PlanDeps["repos"] };
  designDecisions: DesignDecisions;
  buildDecisions: { decide: Decide | null; budget?: (taskId: string) => Promise<{ spent: boolean; minutesLeft: number }>; /** The credentials whose usage window the pipeline holds now: the reviewer then stays on the working family. */ latched?: () => CredentialOwner[] };
  verifyDecisions: { decide: Decide | null; lastRed?: (taskId: string) => Promise<{ recordId: string; job: string } | null> };
  evidenceDecisions: { decide: ((context: EvidenceContext, repoPath: string | null) => Promise<Record<string, unknown>>) | null };
  shipDecisions: { decide: ShipDecide | null };
  /** The stage guards' judge (RFC 0012): the facade a run asks for a key, and the listener and judge that are bound once PackRuns exists. */
  guardJudge: GuardJudgeLink;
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
  repoActive: (repoPath: string | null) => Promise<boolean>;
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
  /** The ticket safety screen, built with the Ticket Machine. */
  ticketScreen: TicketScreen;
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
