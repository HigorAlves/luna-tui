// What every part of the machine is built on: the service ports, the bus, the economy, the code graph, the engines' credentials and the
// decisions that are bound late, once PackRuns exists.
import type { BudgetAlert, EvidenceContext } from "@hardness/contracts";
import { join } from "node:path";
import { CREDENTIALS, PROCESS } from "@hardness/application/shared";
import { Container } from "../container.ts";
import { machineCredentials } from "@hardness/adapters/credentials";
import { imageId, imageLabel, removeContainer, runSandbox } from "@hardness/adapters/docker";
import { fileStore as economyStore } from "@hardness/adapters/economy";
import { defaultBranchFile } from "@hardness/adapters/git";
import { graphifyGraph } from "@hardness/adapters/graph";
import { Bus } from "@hardness/adapters/http";
import { StreamWatcher } from "@hardness/adapters/http";
import { finishedRunsOf } from "@hardness/adapters/persistence";
import { PgTaskStore } from "@hardness/adapters/persistence";
import { economy as economyOver, noEconomy, type Propose } from "@hardness/application/economy";
import { EngineBudgetWatch, engineBudgetGate, gatedCredentials, runtimeKillSwitch } from "@hardness/application/agents";
import { RepoMap } from "@hardness/application/projects";
import { currentStackFacts } from "@hardness/application/ship";
import type { Decide } from "@hardness/application/verify";
import { CONTEXT_FILE } from "@hardness/application/pipeline";
import type { PlanDeps } from "@hardness/application/planning";
import type { ShipDecide } from "@hardness/application/ship";
import { StubStages } from "@hardness/application/pipeline";
import type { TriageSignalDeps } from "@hardness/application/planning";
import { sandboxSizeOf } from "@hardness/domain/shared";
import type { DesignDecisions } from "./stages.ts";
import type { Pipeline } from "@hardness/application/pipeline";
import type { TaskRow } from "@hardness/domain/tasks";
import type { GuardJudgeLink, Machine } from "./machine.ts";

/** A stacked card's parent: what a workspace is cut from, the base it drops and the parent's facts now. */
export interface StackDeps {
  baseFor: (task: TaskRow) => ReturnType<Pipeline["baseOf"]>;
  clearBase: (id: string) => ReturnType<Pipeline["clearBase"]>;
  restacked: (id: string) => ReturnType<Pipeline["restacked"]>;
  hasChildren: (id: string) => Promise<boolean>;
  facts: (slug: string, task: TaskRow) => ReturnType<typeof currentStackFacts>;
  defaultBranch: (repoPath: string, slug?: string) => Promise<string | null>;
}

export function buildServices(m: Machine): Pick<Machine, "github" | "bus" | "stubs" | "watcher" | "factProposer" | "economy" | "graph" | "engineSpend" | "raiseAlert" | "engineBudgets" | "credentials" | "triageSignals" | "planDecisions" | "designDecisions" | "buildDecisions" | "verifyDecisions" | "evidenceDecisions" | "shipDecisions" | "guardJudge" | "stackDeps" | "repoMap"> {
  const { config, db, policies } = m;
  /** One port per service for every call the machine makes; without a credential each call says so (`live.ts`). */
  const { github } = m.live;
  if (!m.live.has("github")) console.warn("no GitHub credential (GITHUB_TOKEN, GH_TOKEN, or one stored through the API): every GitHub call will fail with that reason until one is set");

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
  // The one binding of the credentials token: the gated loader, so a use case that reads the port gets the relay's placeholder and both gates.
  Container.set(CREDENTIALS, credentials);
  if (config.disabledRuntimes.length > 0) console.log(`runtimes off (MACHINE_DISABLE_RUNTIMES): ${config.disabledRuntimes.join(", ")}`);
  /** Triage's signals: the classifier is built after the stages (it needs PackRuns), so it is bound below. */
  const triageSignals: TriageSignalDeps = { classify: null, graph, policy: (repoPath) => policies.for(repoPath), save: (id, patch) => engineSpend.updateTask(id, patch) };
  /** The plan stage's decisions run through PackRuns, which is built below: bound once it exists. */
  const planDecisions: { decide: PlanDeps["decide"]; size: { decide: NonNullable<PlanDeps["size"]>["decide"]; similar?: NonNullable<PlanDeps["size"]>["similar"] }; split: { decompose: NonNullable<PlanDeps["split"]>["decompose"]; check: NonNullable<PlanDeps["split"]>["check"]; depthOf?: NonNullable<PlanDeps["split"]>["depthOf"]; via?: NonNullable<PlanDeps["split"]>["via"] }; repos?: PlanDeps["repos"] } = { decide: null, size: { decide: null }, split: { decompose: null, check: null } };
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
    restacked: (id) => m.pipeline.restacked(id),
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
  /** Ship's review-loop decisions run through PackRuns as the `ship` client: bound once it exists. */
  const shipDecisions: { decide: ShipDecide | null } = { decide: null };
  /** The stage guards' judge (RFC 0012). A run asks for a key. The judge gives a key only when its listener is up and a Jev credential can run the pack. The listener binds it in packs.ts, once PackRuns exists.
   *  The factory's gate needs no listener: `availableFor("factory")` is true when the judge exists and a Jev credential can run the pack. */
  const guardJudge: GuardJudgeLink = {
    current: null,
    server: null,
    facade: {
      port: config.guardJudgePort,
      available: async () => guardJudge.current !== null && guardJudge.server !== null && (await credentials.check("jev")).available,
      availableFor: async () => guardJudge.current !== null && (await credentials.check("jev")).available,
      register: (taskId, trust, runId) => guardJudge.current!.register(taskId, trust, runId),
      revoke: (token) => guardJudge.current?.revoke(token),
      openRun: (runId, taskId, trust) => guardJudge.current!.openRun(runId, taskId, trust),
    },
  };
  /** Where each `owner/name` lives on this machine, for GitHub intake and the PR inbox alike. */
  const repoMap = new RepoMap({ exec: Container.get(PROCESS).exec, map: config.repoMap, reposDir: config.reposDir, file: join(config.stateDir, "repo-links.json") });
  return { github, bus, stubs, watcher, factProposer, economy, graph, engineSpend, raiseAlert, engineBudgets, credentials, triageSignals, planDecisions, designDecisions, buildDecisions, verifyDecisions, evidenceDecisions, shipDecisions, guardJudge, stackDeps, repoMap };
}
