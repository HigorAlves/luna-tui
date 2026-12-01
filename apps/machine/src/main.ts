// Entry point for `pnpm dev`: migrates the database, recovers tasks a previous run left
// mid-stage, then serves the API on localhost.
import { expireKept, keepFolder } from "./application/kept-sandboxes.ts";
import { checkGit } from "./adapters/git/helper.ts";
import { hostBaselineWorkspace, hostFreshWorkspace, readCopy, removeLeftovers, syncPrHead } from "./adapters/git/clone.ts";
import { type BudgetAlert, type CheckSpec, type EvidenceContext, FACTORY_DEFAULTS, JIRA_SETTINGS_DEFAULTS, Ledger, PrAction, type PullRequest, RUN_OR_GATE, type TicketContext, WAITING_ON_USER, isTerminal } from "@hardness/contracts";
import { serve } from "@hono/node-server";

import { createApp } from "./adapters/http/app.ts";
import { readinessProblems } from "./application/readiness.ts";
import { Bus } from "./adapters/http/bus.ts";
import { StreamWatcher } from "./adapters/http/watch.ts";
import { parseSince } from "./adapters/http/metrics.ts";
import { toEvent, toTask } from "./adapters/http/serialize.ts";

import { machineSecrets } from "./bootstrap/machine-secrets.ts";
import { useTruthSecrets } from "./application/ground-truth.ts";
import { tracingOf } from "./application/telemetry.ts";
import { watchLaminar } from "./bootstrap/telemetry.ts";
import { type DesignDecisions, buildPackRuns, buildRealStages, buildRunnerFor } from "./bootstrap/stages.ts";
import { loadConfig, sandboxPolicyNotes } from "./config.ts";
import { createMcpApi } from "./adapters/http/mcp.ts";
import { mcpFactory } from "./bootstrap/mcp.ts";
import { createDataSource, poolSizeFor } from "./adapters/persistence/data-source.ts";
import { computeMetrics } from "./adapters/persistence/metrics-query.ts";
import { pruneOldRuns, prunePackRuns, pruneTombstones, TOMBSTONE_RETENTION_DAYS } from "./adapters/persistence/prune.ts";
import { AUTO_ARCHIVE_GATES, type SlaRow, applySlaActions } from "./application/sla-actions.ts";
import { splitDepth } from "./application/split-depth.ts";
import type { LearningPolicy } from "./application/pack-runs.ts";
import { openTaskIdsOf, pruneLearning } from "./application/learning-prune.ts";
import { evidenceRetentionDays, sweepEvidenceStore } from "./application/evidence-store.ts";
import { sweepImages, sweepJiraIntakeRuns, sweepRunFolders, sweepSlackTriageRuns, sweepTaskState, sweepWorktrees } from "./application/sweep.ts";
import type { EventRow, TaskRow } from "./domain/task.ts";
import { DecisionLog } from "./application/decision-log.ts";
import { randomUUID } from "node:crypto";
import { currentTask } from "./application/task-scope.ts";
import { ownCalls } from "./application/pack-runs.ts";
import { economy as economyOver, noEconomy, type Propose } from "./application/economy.ts";
import { finishedRunsOf } from "./adapters/persistence/finished-runs.ts";
import { fileStore as economyStore } from "./adapters/economy/store.ts";
import { OVERHEAD_PACKS } from "./domain/economy/ledger.ts";
import { DecisionTruth, tagged } from "./application/decision-truth.ts";
import { priorityTruth, escalationTruthWriter, evidenceFeedbackWriter, groundTruthWriter, ticketTruthWriter, writeTruthFile } from "./application/ground-truth.ts";
import { commitsSince, defaultBranchFile, gitIdentity, headCommit, originSlugOf } from "./adapters/git/worktree.ts";
import { ConfigProofs } from "./application/config-proofs.ts";
import type { PlanDeps } from "./application/stages/plan.ts";
import type { Decide } from "./application/stages/check-decide.ts";
import { loadCursor } from "./application/ship-cursor.ts";
import { shipViewOf } from "./application/ship-view.ts";
import { CONTEXT_FILE, retroFactsOf } from "./application/stages/memory.ts";
import { shippedStream } from "./application/ship-loop.ts";
import type { ShipDecide } from "./application/stages/ship-fixes.ts";
import type { TriageSignalDeps } from "./application/stages/triage-signals.ts";
import { createIssueClassifier } from "./application/classify.ts";
import { searchCards } from "./domain/card-search.ts";
import { GitHubIntake } from "./application/intake.ts";
import { GitHubPulls, taskChangeOf } from "./application/pulls.ts";
import { SlackInbox } from "./application/slack-inbox.ts";
import { noTokenSlack } from "./application/slack.ts";
import { createSlackTriager } from "./application/stages/slack-triage-runner.ts";
import { PgSlackStore } from "./adapters/persistence/slack-store.ts";
import { SocketMode } from "./adapters/slack/socket-mode.ts";
import { createSlack } from "./adapters/slack/web-api.ts";
import { createPrTask } from "./application/pr-tasks.ts";
import { PrWatch } from "./application/pr-watch.ts";
import { prFollowUpRunner } from "./application/stages/pr-address.ts";
import { postVerdictRunner } from "./application/stages/pr-review.ts";
import { learnAtMerge } from "./application/review-truth.ts";
import { RepoMap } from "./application/repo-map.ts";
import { ThreadReplies } from "./application/threads.ts";
import { noTokenJira } from "./application/jira.ts";
import { createJira } from "./adapters/jira/rest.ts";
import { JiraIntake, reposUnder } from "./application/jira-intake.ts";
import { JiraSync } from "./application/jira-sync.ts";
import { JiraMapping } from "./application/jira-mapping.ts";
import { oneSite } from "./application/jira-sites.ts";
import { JiraTasks } from "./application/jira-tasks.ts";
import { KeyedLock } from "./application/keyed-lock.ts";
import { JiraWatch } from "./application/jira-watch.ts";
import { SlaClocks } from "./application/sla.ts";
import { createJiraTriager } from "./application/stages/jira-intake-runner.ts";
import { PgPackRunStore } from "./adapters/persistence/pack-run-store.ts";
import { MINUTE_MS, Ticker } from "./application/ticker.ts";
import { ChangeEvidence } from "./application/change-evidence.ts";
import { StatusReport } from "./application/status-report.ts";
import { AccessReview, accessSlicesWriter } from "./application/access-review.ts";
import { IncidentJob } from "./application/incidents.ts";
import { mergeBreach } from "./domain/breach.ts";
import type { Incident } from "./domain/incident.ts";
import { postmortemWriter } from "./application/incident-postmortem.ts";
import { jiraActionsWriter } from "./application/jira-actions.ts";
import { breachAssessor } from "./application/breach-assessment.ts";
import { breachCards } from "./application/breach-card.ts";
import { createSentry } from "./adapters/sentry/rest.ts";
import { createDatadog } from "./adapters/datadog/rest.ts";
import { Vulns } from "./application/vulns.ts";
import { ReleaseNotes, githubReleaseWriter } from "./application/release-notes.ts";
import { ComplianceDrafts, publisher as compliancePublisher } from "./application/compliance-drafts.ts";
import { sharedWiki } from "./adapters/git/wiki.ts";
import { questionnaireWriters } from "./application/compliance-writers.ts";
import { Questionnaires } from "./application/questionnaires.ts";
import { graphifyGraph } from "./adapters/graph/graphify.ts";
import { imageExists, imageId, imageLabel, removeContainer, runSandbox } from "./adapters/docker/docker.ts";
import { repoSecrets } from "./adapters/credentials/repo-secrets.ts";
import { homedir } from "node:os";
import { removeRunNetwork } from "./adapters/docker/egress.ts";
import { sweepRunSecrets } from "./adapters/docker/leftover-secrets.ts";
import { LOCKFILES, type EnvRecord, envOf } from "./domain/env-hash.ts";
import { lockfilesAt, reformattedSince } from "./adapters/git/worktree.ts";
import { GraphWatch } from "./application/graph-watch.ts";
import { approveRepoBase } from "./application/approve-base.ts";
import { repoHealthOf } from "./application/repo-health.ts";
import { sandboxSizeOf } from "./domain/sandbox-bounds.ts";
import { EngineBudgetWatch, engineBudgetGate, gatedCredentials, runtimeKillSwitch } from "./application/engine-gates.ts";
import { PgTaskStore } from "./adapters/persistence/task-store.ts";
import { machineCredentials } from "./adapters/credentials/index.ts";
import { existsSync } from "node:fs";
import { readdir } from "node:fs/promises";
import { basename, join } from "node:path";
import { uniqueRepoForProject } from "./application/context-setup.ts";
import { Backlog } from "./application/backlog.ts";
import { PgTicketStore } from "./adapters/persistence/ticket-store.ts";
import { GitHubTickets } from "./adapters/tickets/github-tickets.ts";
import { JiraTickets } from "./adapters/tickets/jira-tickets.ts";
import { TicketMachine, cardOnce, ticketSource } from "./application/ticket-machine.ts";
import { TicketEvents } from "./application/ticket-events.ts";
import { INTAKE_CLIENT } from "./application/classify.ts";
import type { DedupAnswer } from "./application/intake-dedup.ts";
import { PgBacklogStore } from "./adapters/persistence/backlog-store.ts";
import { configureMachineRepos, configureWorkspacesDir } from "./adapters/git/machine-repo.ts";
import { Pipeline } from "./application/pipeline.ts";
import { ChannelClaims } from "./application/channel-claims.ts";
import { ConversationMachine } from "./application/conversation-machine.ts";
import { enrichConversation } from "./application/conversation-enrich.ts";
import { SlackSender } from "./application/slack-send.ts";
import { ConversationDrafter } from "./application/conversation-draft.ts";
import { ConversationDrafts } from "./application/conversation-drafts.ts";
import { PgDraftStore } from "./adapters/persistence/slack-drafts.ts";
import { evidenceView } from "./domain/conversation-evidence.ts";
import { repoDocs } from "./application/repo-docs.ts";
import { ConversationActions } from "./application/conversation-actions.ts";
import { ConversationTruth } from "./application/conversation-truth.ts";
import { PolicyStore } from "./application/policy.ts";
import { exec } from "./adapters/process/exec.ts";
import { createGitHub } from "./adapters/github/octokit.ts";
import { taskDiff } from "./adapters/git/diff.ts";
import { noTokenGitHub } from "./application/github.ts";
import { designPairsPublished } from "./application/design-publish.ts";
import { pushBranch, realDeliverRunner } from "./application/stages/deliver.ts";
import { PrDesk } from "./application/pr-desk.ts";
import { currentStackFacts } from "./application/stack.ts";
import { similarCards } from "./application/size-estimate.ts";
import { shipRunner } from "./application/stages/ship.ts";
import { StubStages } from "./application/stages/stubs.ts";
import { verifyRunner } from "./application/stages/verify.ts";
import type { StageRunner } from "./application/ports.ts";
import { withReproduce } from "./application/reproduce-checks.ts";
import { pgRepoSignals } from "./adapters/persistence/repo-signals.ts";

const config = loadConfig();
// Each card has a git directory of the machine's own here, never mounted into a container.
configureMachineRepos(join(config.stateDir, "repos"));
configureWorkspacesDir(config.worktreesDir);
const db = createDataSource(config.databaseUrl, poolSizeFor(config.maxConcurrentTasks));
await db.initialize();
const applied = await db.runMigrations();
if (applied.length > 0) {
  console.log(`applied migrations: ${applied.map((m) => m.name).join(", ")}`);
}

/** Every repo's luna.yaml (or older PIPELINE.md), read on demand; shared so a bad edit warns once. */
for (const line of sandboxPolicyNotes(config.sandboxPolicy).warnings) console.warn(line);
const policies = new PolicyStore({ machinePolicy: config.sandboxPolicy });
/** Run traces: a local Laminar (`MACHINE_TRACES`, `LMNR_*`); the no-op without a key. Built before
 *  the pipeline so the first stage run after boot is traced. */
const tracesOffWhy = process.env.MACHINE_TRACES?.trim() ? "MACHINE_TRACES=off" : "no trace key";
const telemetry = await watchLaminar(config.traces, { timer: true, reason: tracesOffWhy });
if (config.traces.mode === "off") console.log(`traces off: ${tracesOffWhy}; decision records and ground truth are still kept`);
/** What each decision pack call leaves (context, answer, verdicts), for evals; off with MACHINE_DECISIONS=off. */
const decisionLog = new DecisionLog({ stateDir: config.stateDir, enabled: config.decisions.enabled });
/** What later facts say a decision should have been, written onto its record; each is a `decision.truth` event on the task. */
// Every ground-truth file passes the machine's secret values and the token shapes before it is written.
useTruthSecrets(() => machineSecrets(config, process.env));
const decisionTruth = new DecisionTruth(decisionLog, {
  // `learning.truth: false` in a card's repository: nothing is learned from that card.
  allowed: async (fact) => (fact.taskId ? (await learningOf(fact.taskId)).learning.truth : fact.repoPath ? repoKeepsTruth(fact.repoPath) : true), told: async (e) => void (e.taskId && (await pipeline.logDecisionTruth(e.taskId, e))) });
// The machine looks for the collector again by itself and says each change; only the note on the default mode is said here.
if (config.traces.mode !== "off" && config.traces.note) console.log(config.traces.note);

/** The nightly housekeeping: old history pruned, closed tasks' checkouts and merged branches
 *  removed, orphaned run folders and superseded runner images gone. Each step fails alone. */
async function sweep(): Promise<void> {
  const step = async (name: string, fn: () => Promise<string | null>) => {
    try {
      const note = await fn();
      if (note) console.log(`sweep: ${note}`);
    } catch (error) {
      console.error(`sweep: ${name} failed`, error);
    }
  };
  await step("prune", async () => {
    if (config.retentionDays <= 0) return null;
    const pruned = await pruneOldRuns(db, config.retentionDays, config.stateDir);
    return pruned.events > 0 || pruned.stageRuns > 0 ? `pruned ${pruned.events} old event(s), ${pruned.stageRuns} old stage run(s)` : null;
  });
  await step("pack runs", async () => {
    const pruned = await prunePackRuns(db, config.retentionDays);
    return pruned > 0 ? `pruned ${pruned} pack run(s) older than ${config.retentionDays} day(s)` : null;
  });
  await step("tombstones", async () => {
    const pruned = await pruneTombstones(db);
    return pruned > 0 ? `pruned ${pruned} task tombstone(s) older than ${TOMBSTONE_RETENTION_DAYS} days` : null;
  });
  await step("worktrees", async () => {
    const swept = await sweepWorktrees(db, config.worktreeRetentionDays);
    return swept.worktrees > 0 ? `removed ${swept.worktrees} closed task worktree(s), ${swept.branches} merged branch(es)` : null;
  });
  await step("git version", async () => {
    const problem = await checkGit();
    return problem ? `${problem}; a ui-designer helper cannot be picked here` : null;
  });
  await step("workspace leftovers", async () => {
    const removed = await removeLeftovers(config.worktreesDir);
    return removed.length > 0 ? `removed ${removed.length} leftover scratch folder(s), helper clone(s) and bundle copy(ies)` : null;
  });
  await step("kept sandboxes", async () => {
    const removed = await expireKept({ stateDir: config.stateDir, keepHours: FACTORY_DEFAULTS.sandbox.keep_hours });
    return removed.length > 0 ? `removed ${removed.length} kept sandbox folder(s) past their keep` : null;
  });
  await step("run folders", async () => {
    const removed = await sweepRunFolders(db, config.stateDir);
    return removed > 0 ? `removed ${removed} run folder(s) no stage run owns` : null;
  });
  await step("task state", async () => {
    const removed = await sweepTaskState(db, config.stateDir);
    return removed > 0 ? `removed ${removed} per-task state dir(s) whose task is gone` : null;
  });
  await step("evidence store", async () => {
    // A repo's `evidence.retention_days` over the machine's; a task whose repo is gone takes the machine's.
    const retention = async (taskId: string): Promise<number> => {
      const rows: { repo_path: string | null }[] = await db.query("select repo_path from tasks where id::text = $1", [taskId]);
      const repo = rows[0]?.repo_path ?? null;
      return evidenceRetentionDays(repo ? await policies.for(repo) : null);
    };
    const removed = await sweepEvidenceStore(config.stateDir, retention, new Date());
    return removed > 0 ? `removed ${removed} evidence pack copy(ies) past retention` : null;
  });
  await step("decision records", async () => {
    const pruned = await pruneLearning({ stateDir: config.stateDir, retentionDays: config.decisions.retentionDays, maxMb: config.decisions.maxMb, openTaskIds: await openTaskIdsOf(db), now: new Date() });
    if (pruned.warning) console.warn(pruned.warning);
    return pruned.records > 0 || pruned.truthFiles > 0 || pruned.skippedLinks.length > 0 ? pruned.line : null;
  });
  await step("slack triage runs", async () => {
    const removed = await sweepSlackTriageRuns(config.stateDir, config.retentionDays);
    return removed > 0 ? `removed ${removed} failed slack triage run folder(s)` : null;
  });
  await step("jira intake runs", async () => {
    const removed = await sweepJiraIntakeRuns(config.stateDir, config.retentionDays);
    return removed > 0 ? `removed ${removed} failed jira intake run folder(s)` : null;
  });
  await step("images", async () => {
    const removed = await sweepImages();
    return removed.length > 0 ? `untagged ${removed.join(", ")}` : null;
  });
}
// A transient hiccup here must not stop the machine from serving; tomorrow's pass retries.
await sweep();
setInterval(() => void sweep(), 24 * 60 * 60 * 1000).unref();

/** One GitHub client for every call the machine makes; without a token each call says so. */
const github = config.githubToken ? createGitHub(config.githubToken) : noTokenGitHub();
if (!config.githubToken) console.warn("no GITHUB_TOKEN (or GH_TOKEN): every GitHub call will fail with that reason until one is set");

const bus = new Bus();
const stubs = new StubStages();
const watcher = new StreamWatcher(bus);

// `pipeline` is assigned below, after the real stages are built — `latestE2e` is only
// ever called once a stage actually runs, by which point `pipeline` is set.
let pipeline: Pipeline;
/** One Graphify code graph per repo, built from its default branch in the runner image. */
// A graph is built in the repository's own image, so the Graphify that built it is the one that reads it; the resolver is bound
// once the stages (and with them the repository images) exist.
let graphImage: (repoPath: string, signal?: AbortSignal) => Promise<string> = async () => config.runnerImage;
// The token economy (RFC 0007): each repository's envelope and cost ledger, folded from every finished run. `MACHINE_ECONOMY=off` keeps none and hands no run anything.
/** The fact proposer: the `fact_propose` pack, run through PackRuns once it exists (bound below). */
const factProposer: { run: Propose | null } = { run: null };
const economy = config.economy ? economyOver(economyStore(config.stateDir), (line) => console.warn(line), (repoPath) => finishedRunsOf(db, repoPath, config.stateDir), (repoPath) => defaultBranchFile(repoPath, [CONTEXT_FILE])) : noEconomy();
const graph = graphifyGraph({ stateDir: config.stateDir, image: (repoPath, signal) => graphImage(repoPath, signal), imageId, graphifyVersion: () => imageLabel(config.runnerImage, "dev.hardness.graphify"), worktreesDir: config.worktreesDir, sandbox: runSandbox, removeStale: removeContainer, limitsOf: async (repoPath) => sandboxSizeOf(await policies.for(repoPath), "trusted") });
/** The graph watch, built below once the pipeline and the repo map exist; a stage with no graph asks it for a first build. */
let graphWatch: GraphWatch | null = null;
/** Each engine's credential as every part of the machine sees it: an engine on a runtime
 *  MACHINE_DISABLE_RUNTIMES turned off, or at a monthly cap (MACHINE_ENGINE_BUDGETS, a repo's
 *  luna.yaml `budget.engines`), is unavailable, as if its credential were missing. */
const engineSpend = new PgTaskStore(db);
/** A spend crossing 80, 90 or 100% of a ceiling: logged, and on `/events` for the board. */
const raiseAlert = (alert: BudgetAlert) => {
  console.warn(`budget: ${alert.scope}${alert.engine ? ` ${alert.engine}` : ""} at ${alert.pct}% ($${alert.spentUsd.toFixed(2)} of $${alert.limitUsd.toFixed(2)})${alert.repo ? ` · ${alert.repo}` : ""}`);
  bus.publish({ type: "budget.alert", alert });
};
const repoEngineBudgets = async (repo: string) => (await policies.for(repo)).engineBudgets;
/** The monthly caps per engine: alerts as a run's cost crosses them, and each engine's standing for `GET /engines`. */
const engineBudgets = new EngineBudgetWatch({ budgets: config.engineBudgets, repoBudgets: repoEngineBudgets, spend: engineSpend, onAlert: raiseAlert });
const credentials = gatedCredentials(machineCredentials({ engineRelay: config.egress.relay }), [
  runtimeKillSwitch(config.disabledRuntimes),
  engineBudgetGate({ budgets: config.engineBudgets, repoBudgets: repoEngineBudgets, spend: engineSpend }),
]);
if (config.disabledRuntimes.length > 0) console.log(`runtimes off (MACHINE_DISABLE_RUNTIMES): ${config.disabledRuntimes.join(", ")}`);
/** Triage's signals: the classifier is built after the stages (it needs PackRuns), so it is bound below. */
const triageSignals: TriageSignalDeps = { classify: null, graph, policy: (repoPath) => policies.for(repoPath), save: (id, patch) => engineSpend.updateTask(id, patch) };
/** The plan stage's decisions run through PackRuns, which is built below: bound once it exists. */
const planDecisions: { decide: PlanDeps["decide"]; size: { decide: NonNullable<PlanDeps["size"]>["decide"]; similar?: NonNullable<PlanDeps["size"]>["similar"] }; split: { decompose: NonNullable<PlanDeps["split"]>["decompose"]; check: NonNullable<PlanDeps["split"]>["check"]; depthOf?: NonNullable<PlanDeps["split"]>["depthOf"]; via?: NonNullable<PlanDeps["split"]>["via"] } } = { decide: null, size: { decide: null }, split: { decompose: null, check: null } };
/** The designer agents' budget and the person's "design off" for a card (RFC 0013): bound once the pipeline exists, read by the plan and e2e stages. */
const designDecisions: DesignDecisions = {};
/** Build's red and scope checks run through PackRuns too: bound once it exists. */
const buildDecisions: { decide: Decide | null; budget?: (taskId: string) => Promise<{ spent: boolean; minutesLeft: number }> } = { decide: null };
/** Verify's finding_classify (and e2e's failure cause) run through PackRuns as the `verify` client: bound once it exists. */
const verifyDecisions: { decide: Decide | null; lastRed?: (taskId: string) => Promise<{ recordId: string; job: string } | null> } = { decide: null };
/** Evidence's format decision runs through PackRuns as the `evidence` client: bound once it exists. */
const evidenceDecisions: { decide: ((context: EvidenceContext, repoPath: string | null) => Promise<Record<string, unknown>>) | null } = { decide: null };
/** The default branch is GitHub's answer for the repository (never the host's clone): unknown is null, and every rule that needs it fails closed. */
const githubDefaultBranch = async (_repoPath: string, slug?: string): Promise<string | null> => (slug ? await github.defaultBranch(slug).catch(() => null) : null);
/** A stacked card's parent, read from the pipeline's rows and GitHub's facts; what the workspace, Deliver, the checklist and the merge rule read. */
const stackDeps = {
  baseFor: (task: Parameters<typeof pipeline.baseOf>[0]) => pipeline.baseOf(task),
  clearBase: (id: string) => pipeline.clearBase(id),
  hasChildren: async (id: string) => (await pipeline.stackedOn(id)).length > 0,
  facts: (slug: string, task: Parameters<typeof pipeline.baseOf>[0]) =>
    currentStackFacts(
      {
        github,
        getTask: (id) => pipeline.get(id).catch(() => null),
        deliveredNumber: async (id) => {
          const number = (await pipeline.latestStageFinish(id, "delivering"))?.detail?.prNumber;
          return typeof number === "number" ? number : null;
        },
        defaultBranch: githubDefaultBranch,
        merged: (id) => pipeline.mergeRecorded(id),
      },
      slug,
      task,
    ),
  defaultBranch: githubDefaultBranch,
};
/** The Jira sites. Until the credential store is wired (bootstrap/areas/jira.ts) the environment's one; `jiraApi` is its client, and each call says so without it. */
const jiraSites = oneSite(config.jira?.site ?? null, config.jira ? createJira(config.jira) : noTokenJira(), config.jira?.tokenExpiresAt ?? null);
const jiraApi = jiraSites.list()[0]?.jira ?? noTokenJira();
/** Which site and project a repository is tied to: with no settings, luna.yaml's project on the only site. */
const jiraMapping = new JiraMapping({ sites: jiraSites, settings: () => JIRA_SETTINGS_DEFAULTS, repoOf: async () => null, policies });
const jiraLocks = new KeyedLock();
/** Ship's review-loop decisions run through PackRuns as the `ship` client: bound once it exists. */
const shipDecisions: { decide: ShipDecide | null } = { decide: null };
const { stubReason, real, resolveConflicts, verifyPack, reproduceChecks, checksExec, proofRig, agentDeps, shipGateProbe, compliance: complianceReview, docsDrift: docsDriftReview } = await buildRealStages(
  config,
  watcher,
  (taskId) => pipeline.latestStageFinish(taskId, "e2e"),
  policies,
  // The retro reads the task's own record: the last implementing ledger and every run so far.
  async (taskId) => {
    // The newest ledger any Build run left, not only the newest run's: a run that stopped before it had one must not make the next start empty.
    const ledger = Ledger.safeParse((await pipeline.latestLedger(taskId)) ?? undefined);
    const runs = (await pipeline.stageRuns(taskId)).map((run) => ({
      stage: run.stage,
      attempt: run.attempt,
      outcome: run.outcome ?? run.status,
      turns: run.turns,
      costUsd: run.costUsd === null ? null : Number(run.costUsd),
      engine: run.engine,
      durationMs: run.startedAt && run.endedAt ? run.endedAt.getTime() - run.startedAt.getTime() : null,
    }));
    return { ledger: ledger.success ? ledger.data : null, runs };
  },
  github,
  credentials,
  triageSignals,
  planDecisions,
  { graph, ensure: (repoPath) => graphWatch?.ensure(repoPath), rebuild: (repoPath) => graphWatch?.requestRebuild(repoPath) },
  buildDecisions,
  verifyDecisions,
  {
    latestFinish: (taskId, stage) => pipeline.latestStageFinish(taskId, stage),
    reports: (taskId) => pipeline.reports(taskId),
    save: (id, patch) => engineSpend.updateTask(id, patch),
    load: async (id) => (await pipeline.get(id)).evidence,
    decisions: evidenceDecisions,
  },
  shipDecisions,
  retroFactsFor,
  decisionTruth,
  // Triage's card_search: the task's own repository's cards, from the board the pipeline keeps.
  { search: async ({ repoPath, selfId, selfSource, query }) => searchCards(await pipeline.list(), query, { repoPath, selfId, selfSource, now: new Date() }) },
  // A stacked card's workspace: what it is cut from and the base it drops, read from the pipeline's rows when a run first makes it.
  stackDeps,
  economy,
  // The review route reads the Jira tickets a PR names, only when Jira is configured.
  config.jira
    ? async (repoPath) => {
        const { site } = await jiraMapping.siteOf(repoPath);
        return site ? { site: site.site, jira: site.jira } : null;
      }
    : null,
  // The review route links a PR to the cards and tickets it is the work of: by fact from the board, else by the `pr_link` decision (Jev only), and keeps the links.
  {
    cards: () => pipeline.list(),
    prUrls: async (id) => (await pipeline.events(id)).flatMap((e) => (e.kind === "stage.pr.opened" && typeof e.payload.url === "string" ? [e.payload.url] : [])),
    decision: {
      // The decision is metered and opt-in: without a Jev credential the fallback is skipped, not moved to a Claude engine.
      available: async () => packRuns !== undefined && (await credentials.check("jev")).available,
      decide: async (prLink) => (await ownCalls(packRuns!).run({ pack: "pr_link", context: { prLink }, stage: "reviewing" }, "review")).answer as Record<string, unknown>,
      overrides: async (repoPath) => (repoPath ? (await policies.for(repoPath)).decisions.pr_link : undefined) ?? {},
    },
    record: (taskId, links, pr) => pipeline.recordReview(taskId, links, pr),
  },
  designDecisions,
);
/** The retro's facts for a task, from the machine's own records. */
async function retroFactsFor(taskId: string) {
  const [task, events, runs, finish] = await Promise.all([pipeline.get(taskId), pipeline.events(taskId), pipeline.stageRuns(taskId), pipeline.latestStageFinish(taskId, "implementing")]);
  const ledger = Ledger.safeParse(finish?.detail?.ledger);
  const cursor = await loadCursor(config.stateDir, taskId);
  const usage = await pipeline.taskUsage(taskId);
  return retroFactsOf({ task, ledger: ledger.success ? ledger.data : null, events, runs: runs.length, cursor, costUsd: usage.spentUsd });
}
if (agentDeps) {
  graphImage = agentDeps.repoImageOf;
  agentDeps.imageEvents.sink = (event) => { if (event.taskId) void pipeline.recordImageEvent(event.taskId, event).catch(() => undefined); else console.warn(`repository image: ${JSON.stringify(event)}`); };
}
/** Verifying always runs for real: the project's checks in the runner image when there is one
 *  (what implementing installed there does not run on the host), else on the host; the review
 *  pack joins when agents are on. */
/** The fresh clone Verify and fixes run on, with a kept folder registered so it ends after sandbox.keep_hours. */
const keptFresh = { ...hostFreshWorkspace, keep: (path: string, taskId: string, runId: string) => keepFolder({ stateDir: config.stateDir, taskId, runId, path, keepHours: FACTORY_DEFAULTS.sandbox.keep_hours }) };
/** Verify's runner for one run, with the card's CI-reproduce checks added to the repository's list. They are read from the machine's stored ci_watch result, never from anything Build wrote. */
const verifyWith = (reproduced: CheckSpec[]) => verifyRunner({
  exec: checksExec,
  runPack: verifyPack,
  // The compliance lead reads Verify's change too, when the repo declares regimes; its wiki is the repo's own, by its origin's slug.
  ...(complianceReview ? { compliance: { ...complianceReview, slugOf: originSlugOf } } : {}),
  // The docs-keeper reads Verify's change too and names the docs it made stale, as nits.
  ...(docsDriftReview ? { docsDrift: { ...docsDriftReview, slugOf: originSlugOf } } : {}),
  // Verify runs on a fresh clone at the head commit, never in the folder Build used.
  fresh: keptFresh,
  // A failing check is asked again on the base, in a throwaway clone: a failure that is there too is the environment's, not the card's.
  baseline: hostBaselineWorkspace,
  // A locked test the formatter reflowed: the review's findings on it are dropped (DISC-53).
  reformattedTests: reformattedSince,
  // The environment Build recorded, and the one Verify's fresh clone has.
  buildEnv: async (taskId) => {
    const env = (await pipeline.latestStageFinish(taskId, "implementing"))?.detail?.env as EnvRecord | undefined;
    return env && typeof env.hash === "string" ? env : null;
  },
  imageOf: agentDeps ? (repoPath, signal) => agentDeps.repoImageOf(repoPath, signal) : async () => config.runnerImage,
  // The image Verify chose once (the sandboxes run in it) is the one compared; only a caller that chose none resolves the repository's image here.
  envOf: async (path, commit, repoPath, image) => envOf({ image: await imageId(image ?? (agentDeps && repoPath ? await agentDeps.repoImageOf(repoPath) : config.runnerImage)), lockfiles: await lockfilesAt(path, commit, LOCKFILES), commit }),
  graph,
  stateDir: config.stateDir,
  get decide() {
    return verifyDecisions.decide;
  },
  policy: async (repoPath) => {
    const { checks, services, decisions, factory } = await policies.for(repoPath);
    return { checks: withReproduce(checks, reproduced), services, decisions, verify: factory.verify, size: factory.size };
  },
});
const realVerifyRunner: StageRunner = async (context) => verifyWith(await reproduceChecks(context))(context);
/** Delivering and shipping need only git and gh, not a Claude credential, so they always run for real. */
const runnerFor = buildRunnerFor({
  real,
  realDeliverRunner: realDeliverRunner(github, { facts: stackDeps.facts, clearBase: stackDeps.clearBase }, resolveConflicts, designPairsPublished({ github, policies, slugOf: originSlugOf })),
  realVerifyRunner,
  shipRunner: shipRunner(github),
  stubRunnerFor: (stage) => stubs.runnerFor(stage),
  pr: {
    // A PR task runs the project's checks before pushing, never the review pack.
    checksOnlyVerifyRunner: verifyRunner({ exec: checksExec, runPack: null, stateDir: config.stateDir }),
    followUpRunner: prFollowUpRunner({
      github,
      exec,
      latestAnswer: async (taskId) => (await pipeline.latestStageFinish(taskId, "addressing"))?.detail?.answer,
    }),
    postVerdictRunner: postVerdictRunner({ github, truth: decisionTruth, stateDir: config.stateDir }),
  },
});

const METRICS_DEBOUNCE_MS = 2_000;
/** The supervisor pass: orphans escalated, paused timers re-armed, free slots filled. */
const SUPERVISOR_MS = 30_000;
let metricsTimer: NodeJS.Timeout | undefined;

/** Streams fresh 7d metrics once after a burst of transitions, so the board need not poll. */
function scheduleMetrics(): void {
  if (metricsTimer) return;
  metricsTimer = setTimeout(() => {
    metricsTimer = undefined;
    pipeline
      .spentTodayUsd()
      .then((spentTodayUsd) =>
        computeMetrics(db, { since: parseSince("7d"), slots: pipeline.slots, budget: { ...pipeline.budget, spentTodayUsd } }),
      )
      .then(
        (metrics) => bus.publish({ type: "task.metrics", metrics }),
        (error: unknown) => console.error("could not publish metrics", error),
      );
  }, METRICS_DEBOUNCE_MS);
  metricsTimer.unref();
}

/** Replies in the thread each task came from, on the moments that matter. */
let replies: ThreadReplies;
/** Moves the linked Jira issue as the task moves, per the repo's luna.yaml. */
let jiraSync: JiraSync;
/** The ticket clocks, computed whenever a task is serialized. */
let slaClocks: SlaClocks;

/** Streams each logged event, plus the whole task whenever its state (or its Jira link) may have changed. */
function publish(event: EventRow): void {
  bus.publish({ type: "task.event", event: toEvent(event) });
  const shipped = shippedStream(event);
  if (shipped) bus.publish(shipped);
  void replies.handle(event);
  void jiraSync.handle(event);
  if (event.kind === "transition" || event.kind === "task.created" || event.kind === "approval.partial" || event.kind.startsWith("jira.")) {
    pipeline.get(event.taskId).then(
      async (task) =>
        bus.publish({ type: "task.updated", task: toTask(task, await pipeline.taskUsage(task.id), await slaClocks.for(task), await pipeline.glance(task.id)), seq: Number(task.seq) }),
      (error: unknown) => console.error("could not publish task update", error),
    );
  }
  if (event.kind === "transition") scheduleMetrics();
}

/** The channels each known repository claims in `conversation.channels`: what makes a channel opted in without a board watch. */
const channelClaims = new ChannelClaims(
  async () => [...Object.values(config.repoMap), ...(await repoMap.remembered())],
  async (repoPath) => {
    const { factory } = await policies.for(repoPath);
    return { conversation: factory.conversation, scoring: factory.scoring };
  },
);

pipeline = new Pipeline(db, runnerFor, {
  economy,
  proposer: factProposer,
  // A card that came from a ticket is split into child tickets, created only after a person approves the split gate (never by a clock or a retry).
  splitTickets: {
    knows: (task) => ticketMachine.ticketOfCard(task),
    create: (task, children, gateId, floor) => ticketMachine.ticketOfCard(task).then(async (origin) => {
      if (!origin) throw new Error("the card's ticket is not known to the Ticket Machine");
      return ticketMachine.splitChildren(origin.key, children, { id: gateId, floor });
    }),
  },
  // A resumed or closed card ends its kept sandbox: the extra folders go, the clone and its kept ref stay.
  releaseKept: async (taskId) => void (await expireKept({ stateDir: config.stateDir, keepHours: FACTORY_DEFAULTS.sandbox.keep_hours, taskId })),
  onEvent: publish,
  // The outside-approver rule reads CODEOWNERS through the code graph port and nothing a model wrote.
  owners: (repoPath, paths) => graph.owners(repoPath, paths),
  // Context setup: by script, through the ports. The history ports and the map are read at call time (they are built below).
  ...(config.publicUrl ? { publicBoardUrl: config.publicUrl } : {}),
  knownRepos: async () => [...Object.values(config.repoMap), ...(await repoMap.remembered())],
  // Intake's duplicate check: one `intake_dedup` call through the packs-on-demand runner, and the backlog as it is at that moment (both read at call time: they are built below).
  dedup: {
    decide: async (context) => {
      if (!packRuns) throw new Error("agents are off: no duplicate check");
      const { answer, recordId } = await ownCalls(packRuns).run({ pack: "intake_dedup", context: { dedup: context } }, INTAKE_CLIENT);
      return { answer: answer as DedupAnswer, ...(recordId ? { recordId } : {}) };
    },
    backlog: {
      list: async () => (await backlog.list()).map((e) => ({ id: e.id, title: e.title, text: e.text, repo: e.repo, sources: e.sources })),
      bump: async (id) => void (await backlog.bump(id)),
      unbump: async (id) => backlog.unbump(id),
    },
  },
  contextSetup: {
    resolveRepo: (slug) => repoMap.resolve(slug),
    channelRepo: (channel) => channelClaims.repoOf(channel),
    // The project's repository is the one known checkout whose own luna.yaml names it; a channel has no such source and stays unresolved.
    projectRepo: async (project) => uniqueRepoForProject(project, [...Object.values(config.repoMap), ...(await repoMap.remembered())], async (repoPath) => (await policies.for(repoPath)).jira?.project ?? null),
    configProject: async (repoPath) => (await policies.for(repoPath)).jira?.project ?? null,
    owners: async (repoPath, text) => {
      const located = await graph.locate(repoPath, text);
      return [...new Set((located?.owners ?? []).flatMap((entry) => entry.owners))];
    },
    history: async (source) => {
      // A private conversation's text goes to no card: nothing is fetched for it.
      if (source.kind === "slack") {
        const conversation = await slackStore.item(`${source.channel}:${source.ts}`).catch(() => null);
        if (conversation?.conversation?.private || (conversation && conversation.channel.kind !== "channel") || (!conversation && /^[DG]/.test(source.channel))) return [];
        return (await slackApi.replies(source.channel, source.ts, "0")).map((m) => ({ author: m.user, text: m.text, at: m.ts }));
      }
      if (source.kind === "jira") return (await (jiraSites.forSource(source)?.jira ?? noTokenJira()).issue(source.key)).comments.map((c) => ({ author: c.author, text: c.text, at: c.created }));
      if (source.kind === "github") return (await github.listPrComments(source.repo, source.number)).map((c) => ({ author: c.author, text: c.body, at: null }));
      return [];
    },
  },
  maxConcurrentTasks: config.maxConcurrentTasks,
  maxPerRepo: config.maxPerRepo,
  maxPerStage: config.maxPerStage,
  budget: { taskUsd: config.taskBudgetUsd, dailyUsd: config.dailyBudgetUsd },
  restartPolicy: config.restartPolicy,
  closeDeps: { exec, worktreeRemove: true, watcher, github },
  sweepRunSecrets: (keep) => sweepRunSecrets(config.stateDir, keep),
  removeRunNetwork: (container) => removeRunNetwork(container),
  // A merged card's retro: the truth file, and the graph misses its Build Report also declared (never written into prompts or rules).
  retroOutputs: {
    stateDir: config.stateDir,
    facts: retroFactsFor,
    graph,
    declaredFiles: async (taskId) => {
      const answer = (await pipeline.latestStageFinish(taskId, "implementing"))?.detail?.answer as { outOfMap?: Array<{ path?: unknown }> } | undefined;
      return (answer?.outOfMap ?? []).flatMap((o) => (typeof o?.path === "string" ? [o.path] : []));
    },
  },
  priorityTruth: (entry) => priorityTruth(config.stateDir, entry),
  truthKept: async (task) => !task.repoPath || (await policies.for(task.repoPath)).factory.learning.truth,
  ...(config.groundTruth ? { designTruth: (_task: unknown, name: string, body: object) => writeTruthFile(config.stateDir, "design_parity", name, body) } : {}),
  ...(config.groundTruth ? { evidenceFeedback: evidenceFeedbackWriter(config.stateDir), groundTruth: groundTruthWriter(config.stateDir), escalationTruth: escalationTruthWriter(config.stateDir), commitsSince, headOf: headCommit } : {}),
  truth: decisionTruth,
  ...(shipGateProbe ? { shipGateProbe, shipProbeMs: config.shipPoll.intervalMs } : {}),
  escalationDecide: buildDecisions,
  policies,
  // The queue's usage windows go by the engine each stage really runs on, credential fallback included.
  ...(agentDeps ? { credentials: agentDeps.credentials } : {}),
  jiraSites: () => jiraSites.list().map((s) => s.site),
  onAlert: raiseAlert,
  engineBudgets,
  telemetry,
});
replies = new ThreadReplies({ pipeline, github, enabled: config.threadReplies, ...(config.slack ? { slack: config.slack } : {}), slackPort: () => (config.slackInbox.userToken ? slackApi : null) });
/** Publishes a task whose Jira link was written. */
const publishJiraTask = (task: TaskRow): void =>
  void Promise.all([slaClocks.for(task), pipeline.glance(task.id), pipeline.taskUsage(task.id)]).then(([sla, glance, usage]) => bus.publish({ type: "task.updated", task: toTask(task, usage, sla, glance), seq: Number(task.seq) }), (error: unknown) => console.error("could not publish task update", error));
jiraSync = new JiraSync({ pipeline, sites: jiraSites, enabled: () => config.jira !== null, publish: publishJiraTask, boardUrl: `http://${config.host}:${config.port}` });
slaClocks = new SlaClocks({ pipeline, defaults: { gate: config.sla.gateSecs, cycle: config.sla.cycleSecs } });
const recovered = await pipeline.recover();
if (recovered > 0) console.log(`escalated ${recovered} task(s) left mid-stage by the last run`);
pipeline.startSupervisor(SUPERVISOR_MS);

/** Where each `owner/name` lives on this machine, for GitHub intake and the PR inbox alike. */
const repoMap = new RepoMap({ map: config.repoMap, reposDir: config.reposDir, file: join(config.stateDir, "repo-links.json") });
const pulls = new GitHubPulls({
  github,
  intervalMs: config.githubPrs.intervalMs,
  allIntervalMs: config.githubPrs.allIntervalMs,
  resolveRepo: (repo) => repoMap.resolve(repo),
  rememberRepo: (repo, path) => repoMap.remember(repo, path),
  findTask: async (repo, number) => {
    // A task that runs shows first; a card only watching the PR (`pr_watch`) shows when nothing runs, so the row says what a key will do.
    const open = (await pipeline.findOpenBySource(repo, number, "github_pr")).filter((t) => !isTerminal(t.state));
    const task = open.find((t) => t.state !== "pr_watch") ?? open[0];
    const route = task ? PrAction.safeParse(task.route) : null;
    return task && route?.success ? { id: task.id, state: task.state, route: route.data } : null;
  },
  publish: (snapshot) => bus.publish({ type: "github.prs", snapshot }),
  publishAll: (snapshot) => bus.publish({ type: "github.prs.all", snapshot }),
  publishActivity: (activity) => bus.publish({ type: "github.activity", activity }),
});
// A PR task that is created, moves or is deleted shows on its PR at once, not at the next poll.
bus.subscribe((message) => {
  const change = taskChangeOf(message);
  if (change) void pulls.taskChanged(change);
});
/** One PR on demand for a client: its detail, Ready for review, a branch's PR, search, and a branch pushed with its PR opened. */
const prDesk = new PrDesk({
  github,
  reposDir: config.reposDir,
  repoll: () => pulls.pollOnce(),
  originOf: originSlugOf,
  push: (branch, cwd) => pushBranch(exec, branch, cwd),
});
/** Cards at `pr_watch` wait for their PR's merge or close; this loop reads each PR on the poller's interval and moves the card. */
const prWatch = new PrWatch({
  github,
  intervalMs: config.githubPrs.intervalMs,
  watching: async () =>
    (await pipeline.watching()).flatMap((task) =>
      task.source?.kind === "github_pr" ? [{ id: task.id, route: task.route, repoPath: task.repoPath, source: { repo: task.source.repo, number: task.source.number }, since: task.stateSince ?? task.updatedAt, ...(task.retries.watchKey ? { watchKey: task.retries.watchKey } : {}) }] : [],
    ),
  // A card that loops back works on the PR's head as it is now; a workspace that cannot be moved there (unpushed commits) leaves the card watching, key unspent.
  sync: async (card) => {
    const task = await pipeline.get(card.id);
    if (task.repoPath && task.worktreePath && task.source?.kind === "github_pr") await syncPrHead(task.repoPath, task.source.headRef, task.worktreePath);
  },
  send: (id, what, key) => pipeline.prWatch(id, what, key),
  // A review's resolved threads still resolved at the merge confirm the decisions that resolved them.
  onMerged: (card, source) => (card.route === "review" ? learnAtMerge({ stateDir: config.stateDir, truth: decisionTruth, github }, card.id, source.repo, source.number) : Promise.resolve()),
  policy: async (repoPath) => (repoPath ? (await policies.for(repoPath)).factory.review : FACTORY_DEFAULTS.review),
});
const prTasks = {
  dispatch: (pr: PullRequest, action: PrAction) => createPrTask({ worktreesDir: config.worktreesDir, pipeline }, pr, action),
};
/** The Slack inbox: your user token reads and posts; the slack_triage pack triages in the stage
 *  container with the same image and credential as the stages, so it is off when they are. */
const slackApi = config.slackInbox.userToken ? createSlack(config.slackInbox.userToken) : noTokenSlack();
const slackStore = new PgSlackStore(db);
const slackSender = new SlackSender(slackApi);
const conversationDrafts = new ConversationDrafts(new PgDraftStore(db), { expiryHours: (channel) => channelClaims.configOf(channel).conversation.draft_expiry_hours });
const triager = agentDeps ? createSlackTriager({ ...agentDeps, store: slackStore }) : null;
/** The questionnaire job is built with the compliance drafts below; the inbox reaches it through this. */
let questionnaireJob: Questionnaires | null = null;
const slackInbox = new SlackInbox({
  onTriaged: (row) => questionnaireJob?.fromSlack(row),
  slack: slackApi,
  sender: slackSender,
  digest: config.slackInbox.digestAt !== null,
  triager,
  store: slackStore,
  intervalMs: config.slackInbox.intervalMs,
  publish: (snapshot) => bus.publish({ type: "slack.items", snapshot }),
  findTask: (id) => pipeline.get(id).catch(() => null),
  linkPr: (refs) => {
    for (const ref of refs) {
      const pr = pulls.find(ref.repo, ref.number);
      if (pr) return { repo: pr.repo, number: pr.number, split: pr.split };
    }
    return null;
  },
  createTask: (input) => pipeline.createTask(input),
  markRead: config.slackInbox.markRead,
  rulesPath: config.slackInbox.rulesPath,
  socketToken: config.slackInbox.appToken,
  retentionDays: config.retentionDays,
  scope: config.slackInbox.scope,
  claims: channelClaims,
  // The Conversation Machine's chain: only where agents are on (the triager exists); the pack runs through `packRuns`, built below.
  ...(triager ? { assessor: { assess: (row) => conversationMachine().assess(row) } } : {}),
  truth: new ConversationTruth(config.stateDir, decisionTruth, () => new Date(), async (thread) => {
    const repo = channelClaims.repoOf(thread.split(":")[0] ?? "");
    return !repo || repoKeepsTruth(repo);
  }),
  drafts: conversationDrafts,
  // The one address a draft about a card may hold whole, read where the drafter reads it.
  cardAddress: (id) => pipeline.prLinkOf(id),
  // The reply draft: one `conversation_reply` run over the card's state, its evidence and the docs, all as data. Built lazily: `packRuns` is below.
  drafter: new ConversationDrafter({
    card: async (id) => {
      const task = await pipeline.get(id).catch(() => null);
      if (!task) return null;
      // The PR address is read where Ship reads it (the last shipping run); the evidence goes through the allowlist.
      return { state: task.state.replace(/_/g, " "), title: task.title, pr: await pipeline.prLinkOf(id), evidence: evidenceView(task.evidence) };
    },
    rank: async (id) => {
      const list = await backlog.list();
      const at = list.findIndex((i) => i.id === id);
      return at < 0 ? null : `it ranks ${at + 1} of ${list.length}`;
    },
    docs: (repo, text) => repoDocs(repo, text),
    tone: (channel, isPrivate) => conversationDrafts.recentEdits(channel, isPrivate),
    run: async (context) => {
      if (!packRuns) throw new Error("agents are off: no model to draft the reply");
      const out = await ownCalls(packRuns).run({ pack: "conversation_reply", context: { conversation: context } }, INTAKE_CLIENT);
      return out.answer as { reply: string; confidence: number };
    },
  }),
  // The relation's action: attach, bump, add. `backlog` is built below; it is read when a conversation is assessed, never before.
  actions: new ConversationActions({
    attachThread: (cardId, thread) => pipeline.attachThread(cardId, thread),
    bump: async (id) => void (await backlog.bump(id)),
    unbump: (id) => backlog.unbump(id),
    addCandidate: async (input) => {
      const added = await backlog.upsertFromSource(input, { createIfMissing: true });
      if (!added) throw new Error("the backlog did not take the candidate");
      return { id: added.id };
    },
    linkedTo: (id) => slackStore.itemsLinkedTo(id),
  }),
});
// Outbound updates of a card (status, questions, the shipped summary) wait as drafts on the thread it came from; the machine posts by itself only
// for a repository whose luna.yaml sets `conversation.auto: on`. Built here, once the store and the drafts exist.
replies = new ThreadReplies({
  pipeline,
  github,
  enabled: config.threadReplies,
  ...(config.slack ? { slack: config.slack } : {}),
  sender: slackSender,
  slackPort: () => (config.slackInbox.userToken ? slackApi : null),
  drafts: conversationDrafts,
  store: slackStore,
  autoOf: async (task) => (task.repoPath ? (await policies.for(task.repoPath)).factory.conversation.auto === "on" : false),
  claimedBy: (channel) => channelClaims.repoOf(channel),
});
const conversationMachine = (): ConversationMachine => {
  if (!packRuns) throw new Error("agents are off: the conversation machine has no model to ask");
  return new ConversationMachine({
    enrich: (row) =>
      enrichConversation(
        row,
        {
          userInfo: (id) => slackApi.userInfo(id),
          isVip: (author) => slackInbox.isVip(author),
          candidates: (repo, source) => pipeline.ticketCandidates(repo, source),
          claimedCandidates: (repo) => pipeline.claimedRepoCandidates(repo),
          claimedBy: (channel) => channelClaims.repoOf(channel),
        },
        new Date(),
      ),
    decide: async (context) => ownCalls(packRuns!).run({ pack: "conversation_assess", context: { conversation: context } }, INTAKE_CLIENT),
    decideRelation: async (context) => ownCalls(packRuns!).run({ pack: "conversation_relation", context: { conversation: context } }, INTAKE_CLIENT),
    config: (channel) => channelClaims.configOf(channel),
  });
};
/** False when a repository's `luna.yaml` says `learning.truth: false`; true when it says nothing or cannot be read. */
async function repoKeepsTruth(repoPath: string): Promise<boolean> {
  return (await policies.for(repoPath).catch(() => null))?.factory.learning.truth ?? true;
}
/** A card's repository: its folder name and the `learning` section of its `luna.yaml`; the defaults for a call that names no card or a card with no repository. */
async function learningOf(taskId: string | undefined): Promise<{ repo: string | null; learning: LearningPolicy }> {
  const repoPath = taskId ? (await pipeline.get(taskId).catch(() => null))?.repoPath ?? null : null;
  if (!repoPath) return { repo: null, learning: FACTORY_DEFAULTS.learning };
  return { repo: basename(repoPath), learning: (await policies.for(repoPath)).factory.learning };
}
/** Packs on demand (`POST /runs`): the stage image, each call with its own engine's credential;
 *  off only with MACHINE_AGENTS=off. Their cost counts toward the day's ceiling, which they obey. */
/** The QA image: the design routes' audit runs in it; without it they answer 503 and the audit's runs fail. */
const qaImageReady = await imageExists(config.runnerQaImage);
const mcpClients = mcpFactory(config);
const packRuns = buildPackRuns(config, {
  policies,
  // The design routes (RFC 0013): bridged design tools through the machine's MCP servers, and the QA image with the target's own credential.
  mcpFor: mcpClients.mcpFor,
  mcpUntrusted: config.mcp.untrusted,
  ...(qaImageReady ? { qaImage: config.runnerQaImage } : {}),
  qaSecrets: repoSecrets({ home: homedir() }),
  ...(config.egress.enabled && agentDeps?.egress ? { egress: agentDeps.egress } : {}),
  credentials,
  // A run that reads a repo (ticket_chat) gets a throwaway copy of its tracked files, never the checkout.
  copyRepo: readCopy,
  store: new PgPackRunStore(db),
  budget: { dailyUsd: pipeline.budget.dailyUsd, spentTodayUsd: () => pipeline.spentTodayUsd() },
  engineBudgets,
  telemetry,
  decisions: decisionLog,
  // The machine's own credential values are redacted from a stored context, beside the token shapes.
  secrets: () => machineSecrets(config, process.env),
  // What the call's repository lets the machine keep: its `learning` section, by the card's repository (a call that names no card keeps the defaults).
  learning: learningOf,
  // A usage limit moves a call to a fallback engine, never to one whose window the pipeline holds.
  latched: () => pipeline.slots.latched.map((latch) => latch.owner),
});
// The last red the card's CI stage called a real failure: its decision record and the failing job, read from the stage's own finish.
verifyDecisions.lastRed = async (taskId) => {
  const detail = (await pipeline.latestStageFinish(taskId, "ci_watch"))?.detail;
  return detail?.class === "real" && typeof detail.classRecord === "string" && typeof detail.classJob === "string" ? { recordId: detail.classRecord, job: detail.classJob } : null;
};
// A run folder a crash left holds a client's context: never kept.
await packRuns?.clearLeftovers();
/** Intake's first read of a new issue: triage_signals on Jev through the same PackRuns, recorded
 *  as the `intake` client. Without a Jev credential it answers nothing and intake runs as before. */
const classifier = packRuns ? createIssueClassifier({ runs: ownCalls(packRuns) }) : null;
if (classifier) triageSignals.classify = (issue, _repoPath, options) => classifier.classify(issue, options);
if (packRuns) planDecisions.decide = async (pack, plan) => tagged(await ownCalls(packRuns).run({ pack, context: { plan }, stage: "plan" }, "plan"));
if (packRuns) planDecisions.size.decide = async (size) => tagged(await ownCalls(packRuns).run({ pack: "size_estimate", context: { size }, stage: "plan" }, "plan"));
// The split exit: the decomposer (an agent pack with no tools) and split_check run through PackRuns as the plan stage's own client; the card's depth is read off its chain of splits.
if (packRuns) planDecisions.split.decompose = async (split) => (await ownCalls(packRuns).run({ pack: "decompose", context: { split }, stage: "plan" }, "plan")).answer as Record<string, unknown>;
if (packRuns) planDecisions.split.check = async (split) => tagged(await ownCalls(packRuns).run({ pack: "split_check", context: { split }, stage: "plan" }, "plan"));
// The size prompt's similar cards: closed cards with a counted diff that the card's own audience may see, nearest first.
planDecisions.size.similar = async (task, card) => similarCards({ ...card, repo: task.repoPath }, await pipeline.closedSized(task), { now: new Date(), lookbackDays: (await policies.for(task.repoPath)).factory.dedup.lookback_days });
planDecisions.split.depthOf = (task) => splitDepth((id) => pipeline.get(id).catch(() => null), task, () => ticketMachine.originHops(task));
planDecisions.split.via = (task) => pipeline.splitVia(task);
if (packRuns) verifyDecisions.decide = async (pack, check) => tagged(await ownCalls(packRuns).run({ pack, context: { check }, stage: "verify" }, "verify"));
if (packRuns) evidenceDecisions.decide = async (evidence) => tagged(await ownCalls(packRuns).run({ pack: "evidence_format", context: { evidence }, stage: "evidence" }, "evidence"));
if (packRuns) shipDecisions.decide = async (pack, ship) => tagged(await ownCalls(packRuns).run({ pack, context: { ship }, stage: "ship" }, "ship"));
buildDecisions.budget = (taskId) => pipeline.buildBudgetState(taskId);
designDecisions.budget = (taskId) => pipeline.designBudgetState(taskId);
designDecisions.cardOff = (taskId) => pipeline.designCardOff(taskId);
designDecisions.waived = (taskId) => pipeline.designWaived(taskId);
designDecisions.picked = (taskId) => pipeline.helperPicked(taskId);
if (packRuns)
  buildDecisions.decide = async (pack, check, repoPath) => {
    const out = await ownCalls(packRuns).run({ pack, context: { check }, stage: "build" }, "build");
    // The loop guard's judge and redirect writer are the economy's own cost: a ledger line beside the work's. A pack run's tokens are the runtime's own count; a run on a runtime that reports none keeps only its cost in dollars.
    if (repoPath && OVERHEAD_PACKS.includes(pack)) void economy.recordOverhead({ repoPath, runId: out.recordId ?? randomUUID(), pack, cardId: currentTask() ?? "", tokens: out.usage.tokens ?? null, costUsd: out.usage.costUsd });
    return tagged(out);
  };
// The proposer runs as an on-demand pack with no tools; the economy records its cost as overhead and validates what it answers.
if (packRuns) factProposer.run = async (propose) => {
  const out = await ownCalls(packRuns).run({ pack: "fact_propose", context: { propose } }, "economy");
  return { answer: out.answer, runId: out.recordId ?? randomUUID(), costUsd: out.usage.costUsd, tokens: out.usage.tokens ?? null };
};
const jiraTasks = config.jira ? new JiraTasks({ sites: jiraSites, pipeline, mapping: jiraMapping, locks: jiraLocks }) : undefined;
/** The shared backlog; the duplicate check reads and bumps it through the pipeline's `dedup` port. */
const backlog = new Backlog({ store: new PgBacklogStore(db), pipeline, staleDays: FACTORY_DEFAULTS.backlog.stale_days, onDecline: (row) => ticketMachine.declineFromBacklog(row.sources), stackOf: (sources) => ticketMachine.stackOfSources(sources) });
/** The Ticket Machine: Jira and GitHub tickets in scope are read, checked, assessed and drafted, then held for a person's tap. Every model call is a pack through `packRuns`; the port's writes are reached only from the tap routes. */
const ticketPack = async (pack: "ticket_validity" | "ticket_assess" | "ticket_recommend" | "ticket_reply", context: TicketContext): Promise<unknown> => {
  if (!packRuns) throw new Error("agents are off: the ticket machine has no model to ask");
  const { answer, recordId } = await ownCalls(packRuns).run({ pack, context: { ticket: context } }, INTAKE_CLIENT);
  return pack === "ticket_recommend" && recordId ? { ...(answer as object), recordId } : answer;
};
const ticketMachine = new TicketMachine({
  store: new PgTicketStore(db),
  port: (tool, site) => (tool === "jira" ? new JiraTickets(jiraSites.resolve(site).jira) : new GitHubTickets(github)),
  intakeLabel: config.githubPoll.label,
  candidates: (ticket, repoPath) => pipeline.ticketCandidates(repoPath, ticketSource(ticket)),
  association: (slug, number) => github.issueAssociation(slug, number),
  record: (id, kind, payload) => pipeline.record(id, kind, payload),
  config: async (repoPath) => (await policies.for(repoPath)).factory,
  locate: async (repoPath, text) => (repoPath ? ((await graph.locate(repoPath, text))?.files ?? []).map((f: { path?: string } | string) => (typeof f === "string" ? f : (f.path ?? ""))).filter(Boolean) : []),
  createCard: (input, key) => cardOnce(pipeline, input, key),
  validity: { decide: async (c) => (await ticketPack("ticket_validity", c)) as never },
  assess: { decide: async (c) => (await ticketPack("ticket_assess", c)) as never },
  recommend: { decide: async (c) => (await ticketPack("ticket_recommend", c)) as never },
  split: {
    decompose: async (split) => {
      if (!packRuns) throw new Error("agents are off: the ticket machine has no model to ask");
      return (await ownCalls(packRuns).run({ pack: "decompose", context: { split }, stage: "plan" }, INTAKE_CLIENT)).answer as Record<string, unknown>;
    },
    check: async (split) => {
      if (!packRuns) throw new Error("agents are off: the ticket machine has no model to ask");
      return tagged(await ownCalls(packRuns).run({ pack: "split_check", context: { split } }, INTAKE_CLIENT)) as never;
    },
  },
  size: {
    decide: async (size) => {
      if (!packRuns) throw new Error("agents are off: the ticket machine has no model to ask");
      return tagged(await ownCalls(packRuns).run({ pack: "size_estimate", context: { size } }, INTAKE_CLIENT)) as never;
    },
    counted: (ids) => pipeline.countedDiffs(ids),
  },
  reply: { write: async (c) => (await ticketPack("ticket_reply", c)) as never },
  backlog: { upsertFromSource: (input, options) => backlog.upsertFromSource(input, options) },
  truth: { learned: (fact) => decisionTruth.learned(fact), draft: async (entry) => void (await ticketTruthWriter(config.stateDir, repoKeepsTruth)(entry)) },
});
// Ticket clocks: computed and kept on the ticket, drafts only. A clock never posts and never approves.
setInterval(() => void ticketMachine.sweepClocks().catch((error: unknown) => console.warn("ticket clocks failed", error)), 10 * 60_000).unref();
const ticketEvents = new TicketEvents({ store: new PgTicketStore(db), machine: ticketMachine, pipeline, config: async (repoPath) => (await policies.for(repoPath)).factory });
/** Every checkout the machine knows: the repo map, the repos dir's remembered ones, and the repos of live tasks. */
const knownRepos = async (): Promise<string[]> => {
  const known = [...Object.values(config.repoMap), ...(await repoMap.remembered())];
  for (const task of await pipeline.list()) if (task.repoPath && !isTerminal(task.state)) known.push(task.repoPath);
  return [...new Set(known)];
};
/** The manager's drafts (RFC 0008): pages wait for a tap, and an approve writes them to the repository's wiki. The evidence job's one model call is the `change_exceptions` pack through PackRuns. */
const complianceDrafts = new ComplianceDrafts({ stateDir: config.stateDir });
// An approve a crash cut short left its draft in `posting`, which nothing takes back: put it back to waiting, as a failed approve would.
void complianceDrafts.recoverPosting().then(
  (count) => count > 0 && console.log(`compliance: ${count} draft(s) left posting by a restart are back to waiting`),
  (error: unknown) => console.warn("compliance drafts: could not recover the drafts left posting", error),
);
const complianceRepos = async (): Promise<string[]> => {
  const slugs = new Set([...config.githubPoll.repos, ...Object.keys(config.repoMap)]);
  for (const path of await knownRepos()) {
    const slug = await originSlugOf(path).catch(() => null);
    if (slug) slugs.add(slug);
  }
  return [...slugs];
};
const changeEvidence = new ChangeEvidence({
  github,
  drafts: complianceDrafts,
  explain: async (exceptions) => {
    if (!packRuns) throw new Error("agents are off: no model to explain the exceptions");
    return (await ownCalls(packRuns).run({ pack: "change_exceptions", context: { exceptions } }, INTAKE_CLIENT)).answer;
  },
  repos: complianceRepos,
  vulns: { list: () => vulns.list() },
  stateDir: config.stateDir,
});
const accessReview = new AccessReview({
  github,
  drafts: complianceDrafts,
  suggest: async (access) => {
    if (!packRuns) throw new Error("agents are off: no model to suggest the access decisions");
    return (await ownCalls(packRuns).run({ pack: "access_review", context: { access } }, INTAKE_CLIENT)).answer;
  },
  repos: complianceRepos,
  managerWikiRepo: config.managerWikiRepo,
  stateDir: config.stateDir,
});
const wiki = sharedWiki(config.stateDir);
/** Incidents (RFC 0008, wave 5): each source the person configured is asked every 5 minutes; one with no credential or setting is left out. */
const incidentSources = {
  sentry: config.sentry ? createSentry(config.sentry) : undefined,
  datadog: config.datadog.apiKey ? { port: createDatadog(config.datadog), scope: config.datadog.scope } : undefined,
  jira: config.jira ? { port: jiraApi, jql: config.incidents.jiraJql } : undefined,
  slack: config.incidents.slackChannel && config.slackInbox.userToken ? { port: slackApi, channel: config.incidents.slackChannel } : undefined,
};
/** The breach assessment runs when an incident starts and again when it resolves, the answer may change; a failed one is kept on the incident as its error. */
const assessBreach = breachAssessor({
  decide: async (breach) => {
    if (!packRuns) throw new Error("agents are off: no model to assess the breach");
    return (await ownCalls(packRuns).run({ pack: "breach_assess", context: { breach } }, INTAKE_CLIENT)).answer;
  },
});
/** An assessment that finds a regime opens the incident's one breach card, so the clocks are on the board. */
const breachCard = breachCards({ pipeline, update: (id, patch) => incidentJob.update(id, patch) });
const reassess = async (incident: Incident): Promise<Incident> => {
  const assessed = (await incidentJob.update(incident.id, { breach: mergeBreach(incident.breach, await assessBreach(incident), new Date().toISOString()) })) ?? incident;
  return breachCard(assessed);
};
/** On resolve, with the fresh assessment, the postmortem pack writes the page and a draft waits for the person. */
const writePostmortem = postmortemWriter({
  drafts: complianceDrafts,
  write: async (postmortem) => {
    if (!packRuns) throw new Error("agents are off: no model to write the postmortem");
    return (await ownCalls(packRuns).run({ pack: "postmortem", context: { postmortem } }, INTAKE_CLIENT)).answer;
  },
  wikiRepo: config.managerWikiRepo,
  // With no Jira the writer holds the no-token port, and approve would fail on the action items after the wiki page: they stay on the page.
  jiraProject: config.jira ? config.incidents.jiraProject : null,
});
if (config.incidents.jiraProject && !config.jira) console.warn("incidents: MACHINE_INCIDENT_JIRA_PROJECT is set but Jira is not configured, so the postmortem action items stay on the page");
const incidentJob: IncidentJob = new IncidentJob({
  stateDir: config.stateDir,
  ...incidentSources,
  onStarted: async (incident) => void (await reassess(incident)),
  onResolved: async (incident) => void (await reassess(incident)),
  // The job runs the postmortem (right after the resolve, then retried hourly, 3 tries) with the stored, reassessed incident.
  postmortem: { has: async (id) => (await complianceDrafts.get(`postmortem:${id}`)) !== null, run: async (incident) => (await writePostmortem(incident)) !== null },
});
const questionnaires = new Questionnaires({
  slack: slackApi,
  jira: (site) => jiraSites.resolve(site).jira,
  wiki: wiki,
  drafts: complianceDrafts,
  run: async (questionnaire) => {
    if (!packRuns) throw new Error("agents are off: no model to answer the questionnaire");
    return (await ownCalls(packRuns).run({ pack: "questionnaire", context: { questionnaire } }, INTAKE_CLIENT)).answer;
  },
  repos: complianceRepos,
  defaultRepo: config.managerWikiRepo ?? null,
  stateDir: config.stateDir,
});
questionnaireJob = questionnaires;
/** Alerts become cards: the `vuln_triage` pack reads each new one with the repository's policy page. */
const vulns = new Vulns({
  github,
  wiki,
  triage: async (context) => {
    if (!packRuns) throw new Error("agents are off: no model to triage the alert");
    return (await ownCalls(packRuns).run({ pack: "vuln_triage", context: { vulns: context } }, INTAKE_CLIENT)).answer;
  },
  pipeline,
  repos: complianceRepos,
  repoPathOf: async (slug) => {
    for (const path of await knownRepos()) if ((await originSlugOf(path).catch(() => null)) === slug) return path;
    return null;
  },
  stateDir: config.stateDir,
});
/** Release notes, on demand: the `release_notes` pack drafts them, and an approve sets the body of the release. */
const releaseNotes = new ReleaseNotes({
  github,
  drafts: complianceDrafts,
  write: async (context) => {
    if (!packRuns) throw new Error("agents are off: no model to write the release notes");
    return (await ownCalls(packRuns).run({ pack: "release_notes", context: { release: context } }, INTAKE_CLIENT)).answer;
  },
});
/** The weekly status for leadership (RFC 0008, wave 7): the previous week's facts, read in-process, go through `capacity_check` and `status_report`; the page waits as a draft. Built whenever the home wiki is set, so the route works with the weekly job off. */
const statusReport = config.managerWikiRepo
  ? new StatusReport({
      drafts: complianceDrafts,
      tasks: () => pipeline.list(),
      metrics: async (since, until) => computeMetrics(db, { since, until, slots: pipeline.slots, budget: { ...pipeline.budget, spentTodayUsd: await pipeline.spentTodayUsd() } }),
      github,
      incidents: incidentJob,
      vulns,
      backlog,
      // Each engine's monthly budget left (null with no cap), and the hours the tasks now paused on a rate limit have waited, on the engine of the stage they resume at.
      headroom: async () => {
        const standings = await engineBudgets.standings();
        const paused = (await pipeline.list()).filter((t) => t.state === "paused_rate_limit");
        return [...standings].map(([engine, s]) => ({
          engine,
          budgetLeftUsd: s.budgetUsd === null ? null : Math.max(0, Math.round((s.budgetUsd - s.spentThisMonthUsd) * 100) / 100),
          rateLimitedHours: Math.round(paused.filter((t) => (t.stages as Record<string, string | undefined>)[t.resumeTo ?? "implementing"] === engine).reduce((sum, t) => sum + (t.stateSince ? Date.now() - t.stateSince.getTime() : 0), 0) / 360_000) / 10,
        }));
      },
      assess: async (capacity) => {
        if (!packRuns) throw new Error("agents are off: no model to check the capacity");
        return (await ownCalls(packRuns).run({ pack: "capacity_check", context: { capacity } }, INTAKE_CLIENT)).answer;
      },
      write: async (status) => {
        if (!packRuns) throw new Error("agents are off: no model to write the status report");
        return (await ownCalls(packRuns).run({ pack: "status_report", context: { status } }, INTAKE_CLIENT)).answer;
      },
      repos: complianceRepos,
      wikiRepo: config.managerWikiRepo,
      // The post goes out as the person, with the Slack user token: with none, approve would fail on it, so the report is wiki only.
      slackChannel: config.slackInbox.userToken ? config.statusReport.slackChannel : null,
      day: config.statusReport.day,
      stateDir: config.stateDir,
    })
  : null;
const compliance = { questionnaires, drafts: complianceDrafts, publisher: compliancePublisher({ drafts: complianceDrafts, wiki, handlers: { access_slices: accessSlicesWriter({ wiki, stateDir: config.stateDir }), jira_actions: jiraActionsWriter({ jira: (site) => jiraSites.resolve(site).jira, stateDir: config.stateDir }), github_release: githubReleaseWriter(github), ...questionnaireWriters({ wiki, sender: slackSender, jira: (site) => jiraSites.resolve(site).jira, stateDir: config.stateDir }) } }), evidence: changeEvidence, access: accessReview, repos: complianceRepos, incidents: incidentJob, vulns, releaseNotes, ...(statusReport ? { status: statusReport } : {}) };
/** A person approves the exact base the repository's luna.yaml (on the user's checkout) names now, or the exact key of the Dockerfile its devcontainer builds now; any other is refused. */
const approveBase = async (repo: string, base: string): Promise<{ ok: true } | { ok: false; reason: string }> => {
  if (!agentDeps) return { ok: false, reason: "repository images are off on this machine" };
  const deps = agentDeps;
  return approveRepoBase({ knownRepos, policyOf: (r) => policies.for(r), sourceOf: (r) => deps.imageSource.for(r), approvals: deps.approvals, approved: (r) => deps.repoImages.approved(r) }, repo, base);
};
/** The MCP servers (RFC 0013): tokens in the state dir, the OAuth redirect at the board's address (`MACHINE_PUBLIC_URL`, else this machine's own port). */
const { store: mcpStore, redirect: mcpRedirect, mcpFor } = mcpClients;
const app = createApp({
  prDesk,
  reposDir: config.reposDir,
  policies,
  qaImage: qaImageReady,
  mcp: createMcpApi({ mcp: mcpFor(), store: mcpStore, redirectUrl: mcpRedirect }),
  knownRepos,
  // The ticket chat's planner reads only the repo map and the remembered repos: a task's repoPath is a client's word.
  chatRepos: () => repoMap.checkouts(),
  // The identity is read on each call, so a machine fixed in place turns healthy without a restart; the token and the stub reason are fixed at boot.
  sandboxPolicy: config.sandboxPolicy,
  tracing: () => tracingOf(telemetry),
  problems: async () => readinessProblems({ githubToken: config.githubToken, identity: await gitIdentity(process.cwd()), stubReason }),
  approveBase,
  ...(config.economy ? { economy: { port: economy, knownRepos, configOf: async (repo: string) => (await policies.for(repo)).factory.economy } } : {}),
  repoHealth: () =>
    repoHealthOf({
      repos: [],
      knownRepos,
      policy: (repoPath) => policies.for(repoPath),
      ...(agentDeps?.egress?.bounds ? { egressBounds: (repoPath: string) => agentDeps.egress!.bounds!(repoPath) } : {}),
      ...(agentDeps ? { source: agentDeps.imageSource } : {}),
      machineImage: config.runnerImage,
      images: { warnings: (repoPath) => agentDeps?.repoImages.warnings(repoPath) ?? [], status: (repoPath) => agentDeps?.repoImages.status(repoPath) ?? null, pending: async (repoPath) => (await agentDeps?.repoImages.pending(repoPath)) ?? null, pendingDockerfile: async (repoPath) => (await agentDeps?.repoImages.pendingDockerfile(repoPath)) ?? null },
      graph,
      watch: { health: (repoPath) => graphWatch?.health(repoPath) ?? { building: false, lastFailure: null } },
    }),
  db,
  pipeline,
  bus,
  backlog,
  tickets: ticketMachine,
  compliance,
  watcher,
  stubs,
  pulls,
  prTasks,
  slack: slackInbox,
  ...(jiraTasks ? { jira: jiraTasks } : {}),
  ...(packRuns ? { runs: packRuns } : {}),
  ...(checksExec && proofRig ? { configProofs: new ConfigProofs({ exec: checksExec, rig: proofRig, gitIdentity, machinePolicy: config.sandboxPolicy }) } : {}),
  // A repo's own runs and cost: its stage runs, the guard's stops and the ledger. Read-only, so it has its own view of the economy's files.
  repoSignals: pgRepoSignals(db, economyStore(config.stateDir)),
  sla: (task) => slaClocks.for(task),
  slaAll: (tasks) => slaClocks.forAll(tasks),
  shipView: async (taskId) => shipViewOf(await loadCursor(config.stateDir, taskId)),
  taskDiff: (worktreePath, repoPath, file) => taskDiff(exec, worktreePath, repoPath, file),
  credentials,
  engineBudgets,
  access: { host: config.host, port: config.port, publicPort: config.publicPort, token: config.apiToken },
});
const server = serve({ fetch: app.fetch, port: config.port, hostname: config.host }, (info) => {
  const agents = [...new Set([...Object.keys(real), "verifying", "delivering", "shipping"])];
  console.log(
    `machine listening on http://${config.host}:${info.port} · real stages: ${agents.join(", ")} · up to ${config.maxConcurrentTasks} task(s) at once${config.apiToken ? " · API token required" : ""}`,
  );
});

if (config.githubPrs.enabled) {
  console.log(`github prs: polling every open PR involving you every ${config.githubPrs.intervalMs / 1000}s, every open PR in your repos every ${config.githubPrs.allIntervalMs / 1000}s`);
  pulls.start();
  prWatch.start();
}

let socket: SocketMode | undefined;
let digestTimer: NodeJS.Timeout | undefined;
if (config.slackInbox.enabled && config.slackInbox.userToken) {
  const { intervalMs, appToken, digestAt } = config.slackInbox;
  console.log(`slack inbox: polling mentions, DMs, threads and watches every ${intervalMs / 1000}s${triager ? " · triage by the slack_triage pack (haiku)" : " · agents off, no triage"}${appToken ? " · Socket Mode on" : ""}`);
  slackInbox.start();
  if (appToken) {
    socket = new SocketMode({
      openSocket: () => slackApi.openSocket(appToken),
      onEvent: (event) => slackInbox.handleSocketEvent(event),
      onState: (state) => slackInbox.setSocketState(state),
    });
    void socket.start();
  }
  if (digestAt) {
    /** Posts the digest to your own DM at `HH:MM` local time, every day. */
    const scheduleDigest = () => {
      const now = new Date();
      const next = new Date(now);
      next.setHours(digestAt.hour, digestAt.minute, 0, 0);
      if (next <= now) next.setDate(next.getDate() + 1);
      digestTimer = setTimeout(() => {
        slackInbox.postDigest().catch((error: unknown) => console.warn("slack inbox: digest failed", error));
        scheduleDigest();
      }, next.getTime() - now.getTime());
      digestTimer.unref();
    };
    scheduleDigest();
  }
} else if (config.slackInbox.enabled) {
  console.log("slack inbox: off until MACHINE_SLACK_USER_TOKEN is set");
}

let intake: GitHubIntake | undefined;
if (config.githubPoll.repos.length > 0) {
  const { repos, intervalMs, label } = config.githubPoll;
  intake = new GitHubIntake({ pipeline, github, repos, label, intervalMs, resolveRepo: (repo) => repoMap.resolve(repo), classifier, tickets: ticketMachine, ticketsAuto: async (repoPath) => (await policies.for(repoPath)).factory.tickets.auto === "on" });
  console.log(`github intake: polling ${repos.join(", ")} every ${intervalMs / 1000}s for ${label}`);
  intake.start();
}

/** Jira: the linked issues refreshed every five minutes, and each repo's intake JQL polled at its own `every`. */
let jiraWatch: JiraWatch | undefined;
let jiraIntake: JiraIntake | undefined;
if (config.jira) {
  jiraWatch = new JiraWatch({
    pipeline,
    sites: jiraSites,
    tickets: ticketEvents,
    intervalMs: 5 * MINUTE_MS,
    retryBlocked: (task) => jiraSync.retry(task),
    publish: publishJiraTask,
  });
  jiraWatch.start();
  const jiraTriager = agentDeps ? createJiraTriager(agentDeps) : null;
  jiraIntake = new JiraIntake({
    questionnaires,
    pipeline,
    sites: jiraSites,
    mapping: jiraMapping,
    locks: jiraLocks,
    triager: jiraTriager,
    classifier,
    tickets: ticketMachine,
    // Every checkout the machine knows: the repo map, the repos dir, and the repos of existing tasks.
    repos: async () => {
      const known = [...Object.values(config.repoMap), ...(await reposUnder(config.reposDir, { readdir, exists: existsSync }))];
      for (const task of await pipeline.list()) if (task.repoPath) known.push(task.repoPath);
      return [...new Set(known)];
    },
  });
  jiraIntake.start();
  console.log(`jira: ${config.jira.site} · linked issues refreshed every 5m · intake per repo's luna.yaml${jiraTriager ? " through the jira_intake pack (sonnet)" : " (agents off: issues imported as written)"}`);
} else {
  console.log("jira: off until MACHINE_JIRA_SITE, MACHINE_JIRA_EMAIL and MACHINE_JIRA_TOKEN are set");
}

/** The graph watch: each repo's graph is rebuilt when its default branch moves, and built when it has none. */
graphWatch = new GraphWatch({
  graph,
  policies,
  repos: knownRepos,
  skip: (repoPath) => pulls.isCloning(repoPath),
});
const graphTicker = config.agents && config.graphIntervalSecs !== null ? new Ticker(() => void graphWatch?.tick(), config.graphIntervalSecs * 1000) : null;
if (graphTicker) {
  graphTicker.start();
  void graphWatch?.tick();
  console.log(`graph: each repo's code graph rebuilt when its default branch moves, checked every ${config.graphIntervalSecs}s`);
} else {
  console.log("graph: off (MACHINE_GRAPH_INTERVAL=off or agents off); stages run without a code graph");
}

/** The monthly evidence job: a daily tick that builds the previous month once per repo (the cursor says which are done), and a first one shortly after boot. Never one long timer: Node clamps a delay over about 24.8 days to 1 ms. */
const complianceTicker = config.complianceEvidence ? new Ticker(() => void changeEvidence.tick().catch((error: unknown) => console.warn("compliance evidence failed", error)), 24 * 60 * MINUTE_MS) : null;
const complianceFirst = complianceTicker ? setTimeout(() => void changeEvidence.tick().catch((error: unknown) => console.warn("compliance evidence failed", error)), 2 * MINUTE_MS) : null;
complianceFirst?.unref();
complianceTicker?.start();
console.log(complianceTicker ? "compliance: change-management evidence for each repo's previous month, checked daily; drafts wait in the Compliance view" : "compliance: monthly evidence off (MACHINE_COMPLIANCE_EVIDENCE=off); drafts still listed");
/** The weekly status report: an hourly tick, since the cursor says whether the week is done and the job itself waits for its day and hour. */
const statusTicker = config.statusReport.enabled && statusReport ? new Ticker(() => void statusReport.tick().catch((error: unknown) => console.warn("status report failed", error)), 60 * MINUTE_MS) : null;
statusTicker?.start();
console.log(statusTicker ? `status report: the previous week's report drafted on ${config.statusReport.day} from 08:00, checked hourly${config.statusReport.slackChannel && config.slackInbox.userToken ? ", summary to its Slack channel on approve" : config.statusReport.slackChannel ? ", wiki only (MACHINE_STATUS_SLACK_CHANNEL needs the Slack user token)" : ", wiki only (no MACHINE_STATUS_SLACK_CHANNEL)"}` : "status report: weekly job off (needs MACHINE_MANAGER_WIKI_REPO, and MACHINE_STATUS_REPORT is not off)");
/** The quarterly access review: its own daily tick, since the cursor says which orgs are done with the quarter; it needs MACHINE_MANAGER_WIKI_REPO and says so once without it. */
const accessTicker = config.accessReview ? new Ticker(() => void accessReview.tick().catch((error: unknown) => console.warn("compliance access review failed", error)), 24 * 60 * MINUTE_MS) : null;
const accessFirst = accessTicker ? setTimeout(() => void accessReview.tick().catch((error: unknown) => console.warn("compliance access review failed", error)), 3 * MINUTE_MS) : null;
accessFirst?.unref();
accessTicker?.start();

const incidentSourceNames = Object.entries(incidentSources).filter(([, v]) => v).map(([k]) => k);
const incidentTicker = config.incidents.enabled && incidentSourceNames.length > 0 ? new Ticker(() => void incidentJob.tick().catch((error: unknown) => console.warn("incidents failed", error)), 5 * MINUTE_MS) : null;
incidentTicker?.start();
console.log(incidentTicker ? `incidents: reading ${incidentSourceNames.join(", ")} every 5 minutes` : "incidents: off (MACHINE_INCIDENTS=off, or no Sentry, Datadog, Jira or Slack channel configured)");

/** The minute tick: a gate goes overdue, a stage passes 80% of its target, with no event to say so. */
// Alerts are read every six hours, and once soon after boot; with no GitHub token every read refuses and the pass only logs.
const vulnsTicker = config.vulnTriage ? new Ticker(() => void vulns.tick().catch((error: unknown) => console.warn("compliance vulns failed", error)), 6 * 60 * MINUTE_MS) : null;
const vulnsFirst = vulnsTicker ? setTimeout(() => void vulns.tick().catch((error: unknown) => console.warn("compliance vulns failed", error)), 3 * MINUTE_MS) : null;
vulnsFirst?.unref();
vulnsTicker?.start();
console.log(vulnsTicker ? "compliance: Dependabot and code-scanning alerts become cards with deadlines, checked every 6 hours" : "compliance: alert triage off (MACHINE_VULN_TRIAGE=off)");
const slaTicker = new Ticker(() => {
  void pipeline
    .list()
    .then((tasks) => slaClocks.flipped(tasks))
    .then(async (flipped) => {
      for (const { task, sla } of flipped) bus.publish({ type: "task.updated", task: toTask(task, await pipeline.taskUsage(task.id), sla, await pipeline.glance(task.id)), seq: Number(task.seq) });
    })
    .then(() => pipeline.list())
    .then(async (tasks) => {
      // A gate past its clock reminds once; a ticket left at an intake gate past `sla.archive` is archived.
      // A card at a state that holds a stage or a gate has a gate clock only while an approval is open.
      const gated: typeof tasks = [];
      for (const task of tasks) if (RUN_OR_GATE.has(task.state) ? (await pipeline.approvals(task.id)).some((a) => a.decision === null) : WAITING_ON_USER.has(task.state)) gated.push(task);
      const clocks = await slaClocks.forAll(gated);
      const rows: SlaRow[] = [];
      for (const task of gated) {
        const sla = clocks.get(task.id) ?? null;
        const policy = await pipeline.policyFor(task.repoPath);
        const targets = policy.sla;
        // The diagram's `triage.sla.archive_days` (five) when the repo's sla block says nothing; 0 turns it off.
        const defaultArchive = policy.factory.triage.sla.archive_days > 0 ? policy.factory.triage.sla.archive_days * 86_400 : null;
        const archiving = AUTO_ARCHIVE_GATES.has(task.state) && (targets.archive !== undefined ? typeof targets.archive === "number" : defaultArchive !== null);
        // The plan gate also escalates to a person after the diagram's `plan.sla.escalate_days` (five); 0 turns it off.
        const escalateDays = task.state === "awaiting_approval" ? policy.factory.plan.sla.escalate_days : task.state === "awaiting_ship" ? policy.factory.ship.sla.escalate_days : 0;
        const escalateAfter = escalateDays > 0 ? escalateDays * 86_400 : null;
        if (!sla?.gate?.overdue && !archiving && escalateAfter === null) continue;
        const events = await pipeline.events(task.id);
        const latest = (kind: string) => {
          const found = events.filter((event) => event.kind === kind);
          return found.length ? new Date(Math.max(...found.map((event) => event.at.getTime()))) : null;
        };
        // Who the escalation names comes from CODEOWNERS (the gate's `ruleOwners`), never from the code map's own `owners`.
        const open = escalateAfter === null ? undefined : (await pipeline.approvals(task.id)).find((a) => a.decision === null);
        // The ship approval names the release owners its own request carries (`ship.release_owners`, else CODEOWNERS at the base ref).
        const ruleOwners = task.state === "awaiting_ship" ? { state: "ok", owners: open?.requested.releaseOwners } : (open?.requested.ruleOwners as { state?: unknown; owners?: unknown } | undefined);
        const owners = ruleOwners?.state === "ok" ? ruleOwners.owners : [];
        rows.push({ task, sla, targets, defaultArchive, escalateAfter, lastReminderAt: latest("sla.reminder"), lastEscalationAt: latest("sla.escalated"), escalateTo: Array.isArray(owners) ? owners.map(String) : [] });
      }
      await applySlaActions(rows, new Date(), { record: (id, kind, payload) => pipeline.record(id, kind, payload), archive: (id, reason) => pipeline.archive(id, reason, { onlyFrom: AUTO_ARCHIVE_GATES }) });
    })
    .catch((error: unknown) => console.warn("sla tick failed", error));
}, MINUTE_MS);
slaTicker.start();

async function shutdown(): Promise<void> {
  intake?.stop();
  jiraWatch?.stop();
  jiraIntake?.stop();
  slaTicker.stop();
  graphTicker?.stop();
  complianceTicker?.stop();
  incidentTicker?.stop();
  vulnsTicker?.stop();
  if (vulnsFirst) clearTimeout(vulnsFirst);
  if (complianceFirst) clearTimeout(complianceFirst);
  accessTicker?.stop();
  statusTicker?.stop();
  if (accessFirst) clearTimeout(accessFirst);
  pulls.stop();
  prWatch.stop();
  slackInbox.stop();
  socket?.stop();
  if (digestTimer) clearTimeout(digestTimer);
  pipeline.stopSupervisor();
  server.close();
  await pipeline.shutdown();
  await telemetry.flush();
  await db.destroy();
  process.exit(0);
}
process.once("SIGINT", shutdown);
process.once("SIGTERM", shutdown);
