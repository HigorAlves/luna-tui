// What every part of the machine is built on: the service ports, the bus, the economy, the code graph, the engines' credentials and the
// decisions that are bound late, once PackRuns exists.
import type { BudgetAlert, EvidenceContext } from "@hardness/contracts";
import { join } from "node:path";
import { machineCredentials } from "../adapters/credentials/index.ts";
import { imageId, imageLabel, removeContainer, runSandbox } from "../adapters/docker/docker.ts";
import { fileStore as economyStore } from "../adapters/economy/store.ts";
import { defaultBranchFile } from "../adapters/git/worktree.ts";
import { createGitHub } from "../adapters/github/octokit.ts";
import { graphifyGraph } from "../adapters/graph/graphify.ts";
import { Bus } from "../adapters/http/bus.ts";
import { StreamWatcher } from "../adapters/http/watch.ts";
import { createJira } from "../adapters/jira/rest.ts";
import { finishedRunsOf } from "../adapters/persistence/finished-runs.ts";
import { PgTaskStore } from "../adapters/persistence/task-store.ts";
import { createSlack } from "../adapters/slack/web-api.ts";
import { economy as economyOver, noEconomy, type Propose } from "../application/economy.ts";
import { EngineBudgetWatch, engineBudgetGate, gatedCredentials, runtimeKillSwitch } from "../application/engine-gates.ts";
import { noTokenGitHub } from "../application/github.ts";
import { noTokenJira } from "../application/jira.ts";
import { RepoMap } from "../application/repo-map.ts";
import { noTokenSlack } from "../application/slack.ts";
import { currentStackFacts } from "../application/stack.ts";
import type { Decide } from "../application/stages/check-decide.ts";
import { CONTEXT_FILE } from "../application/stages/memory.ts";
import type { PlanDeps } from "../application/stages/plan.ts";
import type { ShipDecide } from "../application/stages/ship-fixes.ts";
import { StubStages } from "../application/stages/stubs.ts";
import type { TriageSignalDeps } from "../application/stages/triage-signals.ts";
import { sandboxSizeOf } from "../domain/sandbox-bounds.ts";
import type { DesignDecisions } from "./stages.ts";
import type { Pipeline } from "../application/pipeline.ts";
import type { TaskRow } from "../domain/task.ts";
import type { Machine } from "./machine.ts";

/** A stacked card's parent: what a workspace is cut from, the base it drops and the parent's facts now. */
export interface StackDeps {
  baseFor: (task: TaskRow) => ReturnType<Pipeline["baseOf"]>;
  clearBase: (id: string) => ReturnType<Pipeline["clearBase"]>;
  hasChildren: (id: string) => Promise<boolean>;
  facts: (slug: string, task: TaskRow) => ReturnType<typeof currentStackFacts>;
  defaultBranch: (repoPath: string, slug?: string) => Promise<string | null>;
}

export function buildServices(m: Machine): Pick<Machine, "github" | "bus" | "stubs" | "watcher" | "factProposer" | "economy" | "graph" | "engineSpend" | "raiseAlert" | "engineBudgets" | "credentials" | "triageSignals" | "planDecisions" | "designDecisions" | "buildDecisions" | "verifyDecisions" | "evidenceDecisions" | "shipDecisions" | "stackDeps" | "jiraApi" | "slackApi" | "repoMap"> {
  const { config, db, policies } = m;
  /** One GitHub client for every call the machine makes; without a token each call says so. */
  const github = config.githubToken ? createGitHub(config.githubToken) : noTokenGitHub();
  if (!config.githubToken) console.warn("no GITHUB_TOKEN (or GH_TOKEN): every GitHub call will fail with that reason until one is set");

  const bus = new Bus();
  const stubs = new StubStages();
  const watcher = new StreamWatcher(bus);
  // The token economy (RFC 0007): each repository's envelope and cost ledger, folded from every finished run. `MACHINE_ECONOMY=off` keeps none and hands no run anything.
  /** The fact proposer: the `fact_propose` pack, run through PackRuns once it exists (bound below). */
  const factProposer: { run: Propose | null } = { run: null };
  const economy = config.economy ? economyOver(economyStore(config.stateDir), (line) => console.warn(line), (repoPath) => finishedRunsOf(db, repoPath, config.stateDir), (repoPath) => defaultBranchFile(repoPath, [CONTEXT_FILE])) : noEconomy();
  /** One Graphify code graph per repo, built from its default branch in the runner image. A graph is built in the repository's own image, so the Graphify
   *  that built it is the one that reads it; the resolver (`m.graphImage`) is bound once the stages, and with them the repository images, exist. */
  const graph = graphifyGraph({ stateDir: config.stateDir, image: (repoPath, signal) => m.graphImage(repoPath, signal), imageId, graphifyVersion: () => imageLabel(config.runnerImage, "dev.hardness.graphify"), worktreesDir: config.worktreesDir, sandbox: runSandbox, removeStale: removeContainer, limitsOf: async (repoPath) => sandboxSizeOf(await policies.for(repoPath), "trusted") });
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
  const stackDeps: StackDeps = {
    baseFor: (task) => m.pipeline.baseOf(task),
    clearBase: (id) => m.pipeline.clearBase(id),
    hasChildren: async (id) => (await m.pipeline.stackedOn(id)).length > 0,
    facts: (slug, task) =>
      currentStackFacts(
        {
          github,
          getTask: (id) => m.pipeline.get(id).catch(() => null),
          deliveredNumber: async (id) => {
            const number = (await m.pipeline.latestStageFinish(id, "delivering"))?.detail?.prNumber;
            return typeof number === "number" ? number : null;
          },
          defaultBranch: githubDefaultBranch,
          merged: (id) => m.pipeline.mergeRecorded(id),
        },
        slug,
        task,
      ),
    defaultBranch: githubDefaultBranch,
  };
  /** One Jira client for every call; without the three variables each call says so and nothing syncs. */
  const jiraApi = config.jira ? createJira(config.jira) : noTokenJira();
  /** Ship's review-loop decisions run through PackRuns as the `ship` client: bound once it exists. */
  const shipDecisions: { decide: ShipDecide | null } = { decide: null };
  /** The Slack inbox: your user token reads and posts; the slack_triage pack triages in the stage
   *  container with the same image and credential as the stages, so it is off when they are. */
  const slackApi = config.slackInbox.userToken ? createSlack(config.slackInbox.userToken) : noTokenSlack();
  /** Where each `owner/name` lives on this machine, for GitHub intake and the PR inbox alike. */
  const repoMap = new RepoMap({ map: config.repoMap, reposDir: config.reposDir, file: join(config.stateDir, "repo-links.json") });
  return { github, bus, stubs, watcher, factProposer, economy, graph, engineSpend, raiseAlert, engineBudgets, credentials, triageSignals, planDecisions, designDecisions, buildDecisions, verifyDecisions, evidenceDecisions, shipDecisions, stackDeps, jiraApi, slackApi, repoMap };
}
