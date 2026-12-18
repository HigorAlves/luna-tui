// Each stage's runner: the real agent packs, Verify on a fresh clone, Deliver and Ship, and the stubs.
import { type CheckSpec, FACTORY_DEFAULTS, Ledger } from "@hardness/contracts";
import { Container } from "../container.ts";
import { FS, GIT, PROCESS } from "@hardness/application/shared";
import { imageId } from "@hardness/adapters/docker";
import { hostBaselineWorkspace, hostFreshWorkspace } from "@hardness/adapters/git";
import { originSlugOf, lockfilesAt, reformattedSince } from "@hardness/adapters/git";
import { designPairsPublished } from "@hardness/application/e2e";
import { keepFolder } from "@hardness/application/sandbox";
import { ownCalls } from "@hardness/application/agents";
import type { StageRunner } from "@hardness/application/shared";
import { withReproduce } from "@hardness/application/verify";
import { loadCursor } from "@hardness/application/ship";
import { realDeliverRunner } from "@hardness/application/ship";
import { retroFactsOf } from "@hardness/application/pipeline";
import { postVerdictRunner } from "@hardness/application/review";
import { shipRunner } from "@hardness/application/ship";
import { verifyRunner } from "@hardness/application/verify";
import { searchCards } from "@hardness/domain/tasks";
import { LOCKFILES, type EnvRecord, envOf } from "@hardness/domain/shared";
import { trustedBotsOf } from "@hardness/application/github";
import { buildRealStages, buildRunnerFor } from "./stages.ts";
import type { Machine } from "./machine.ts";

/** What the ship watch and the CI watch are given of the machine: they belong to a run under way, so no settings area stops them; another account ends a pass.
 *  The review bots are read from `settings/github` at each use, so a change applies without a restart. */
export const githubWatchOf = (m: Pick<Machine, "githubFence" | "settings">) => ({ fence: m.githubFence, trustedBots: async () => trustedBotsOf(m.settings.get("github").values) });

export async function buildRunners(m: Machine): Promise<Pick<Machine, "stubReason" | "real" | "checksExec" | "proofRig" | "agentDeps" | "shipGateProbe" | "runnerFor" | "retroFactsFor">> {
  const { config, policies, decisionTruth, github, stubs, economy, graph, engineSpend, credentials, triageSignals, planDecisions, designDecisions, buildDecisions, verifyDecisions, evidenceDecisions, shipDecisions, stackDeps } = m;
  const { stubReason, real, resolveConflicts, verifyPack, reproduceChecks, checksExec, proofRig, agentDeps, shipGateProbe, compliance: complianceReview, docsDrift: docsDriftReview } = await buildRealStages(
    config,
    (taskId) => m.pipeline.latestStageFinish(taskId, "e2e"),
    policies,
    // The retro reads the task's own record: the last implementing ledger and every run so far.
    async (taskId) => {
      // The newest ledger any Build run left, not only the newest run's: a run that stopped before it had one must not make the next start empty.
      const ledger = Ledger.safeParse((await m.pipeline.latestLedger(taskId)) ?? undefined);
      const runs = (await m.pipeline.stageRuns(taskId)).map((run) => ({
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
    { graph, ensure: (repoPath) => m.graphWatch?.ensure(repoPath), rebuild: (repoPath) => m.graphWatch?.requestRebuild(repoPath) },
    buildDecisions,
    verifyDecisions,
    {
      latestFinish: (taskId, stage) => m.pipeline.latestStageFinish(taskId, stage),
      reports: (taskId) => m.pipeline.reports(taskId),
      save: (id, patch) => engineSpend.updateTask(id, patch),
      load: async (id) => (await m.pipeline.get(id)).evidence,
      decisions: evidenceDecisions,
    },
    shipDecisions,
    retroFactsFor,
    decisionTruth,
    // Triage's card_search: the task's own repository's cards, from the board the pipeline keeps.
    { search: async ({ repoPath, selfId, selfSource, query }) => searchCards(await m.pipeline.list(), query, { repoPath, selfId, selfSource, now: new Date() }) },
    // A stacked card's workspace: what it is cut from and the base it drops, read from the pipeline's rows when a run first makes it.
    stackDeps,
    economy,
    // The review route reads the Jira tickets a PR names, only when Jira is configured.
    (repoPath) => m.jira.forReview(repoPath),
    // The review route links a PR to the cards and tickets it is the work of: by fact from the board, else by the `pr_link` decision (Jev only), and keeps the links.
    {
      cards: () => m.pipeline.list(),
      prUrls: async (id) => (await m.pipeline.events(id)).flatMap((e) => (e.kind === "stage.pr.opened" && typeof e.payload.url === "string" ? [e.payload.url] : [])),
      decision: {
        // The decision is metered and opt-in: without a Jev credential the fallback is skipped, not moved to a Claude engine.
        available: async () => m.packRuns !== undefined && (await credentials.check("jev")).available,
        decide: async (prLink) => (await ownCalls(m.packRuns!).run({ pack: "pr_link", context: { prLink }, stage: "reviewing" }, "review")).answer as Record<string, unknown>,
        overrides: async (repoPath) => (repoPath ? (await policies.for(repoPath)).decisions.pr_link : undefined) ?? {},
      },
      record: (taskId, links, pr) => m.pipeline.recordReview(taskId, links, pr),
    },
    designDecisions,
    githubWatchOf(m),
    // The stage guards' judge: the listener binds it once PackRuns exists. Until then, and with no Jev credential, a guard has none.
    m.guardJudge.facade,
    retroGroundFor,
  );
  /** The retro's facts for a task, from the machine's own records. */
  async function retroFactsFor(taskId: string) {
    const [task, events, runs, finish] = await Promise.all([m.pipeline.get(taskId), m.pipeline.events(taskId), m.pipeline.stageRuns(taskId), m.pipeline.latestStageFinish(taskId, "implementing")]);
    const ledger = Ledger.safeParse(finish?.detail?.ledger);
    const cursor = await loadCursor(config.stateDir, taskId);
    const usage = await m.pipeline.taskUsage(taskId);
    return retroFactsOf({ task, ledger: ledger.success ? ledger.data : null, events, runs: runs.length, cursor, costUsd: usage.spentUsd });
  }
  /** What the retro's numbers are counted from: the last implementing run's ledger and changed files. Kept apart from the facts, which go to the model. */
  async function retroGroundFor(taskId: string) {
    const finish = await m.pipeline.latestStageFinish(taskId, "implementing");
    const ledger = Ledger.safeParse(finish?.detail?.ledger);
    const changed = (finish?.detail?.scope as { facts?: { changed?: unknown } } | undefined)?.facts?.changed;
    return { slices: ledger.success ? ledger.data.slices : [], changed: Array.isArray(changed) ? changed.filter((p): p is string => typeof p === "string") : [] };
  }
  if (agentDeps) {
    m.graphImage = agentDeps.repoImageOf;
    agentDeps.imageEvents.sink = (event) => { if (event.taskId) void m.pipeline.recordImageEvent(event.taskId, event).catch(() => undefined); else console.warn(`repository image: ${JSON.stringify(event)}`); };
  }
  /** Verifying always runs for real: the project's checks in the runner image when there is one
   *  (what implementing installed there does not run on the host), else on the host; the review
   *  pack joins when agents are on. */
  /** The fresh clone Verify and fixes run on, with a kept folder registered so it ends after sandbox.keep_hours. */
  const keptFresh = { ...hostFreshWorkspace, keep: (path: string, taskId: string, runId: string) => keepFolder({ stateDir: config.stateDir, taskId, runId, path, keepHours: FACTORY_DEFAULTS.sandbox.keep_hours }) };
  /** Verify's runner for one run, with the card's CI-reproduce checks added to the repository's list. They are read from the machine's stored ci_watch result, never from anything Build wrote. */
  const verifyWith = (reproduced: CheckSpec[]) => verifyRunner({
    git: Container.get(GIT),
    fs: Container.get(FS),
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
      const env = (await m.pipeline.latestStageFinish(taskId, "implementing"))?.detail?.env as EnvRecord | undefined;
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
    realDeliverRunner: realDeliverRunner(Container.get(GIT), Container.get(PROCESS), github, { facts: stackDeps.facts, clearBase: stackDeps.clearBase }, resolveConflicts, designPairsPublished({ github, policies, slugOf: originSlugOf })),
    realVerifyRunner,
    shipRunner: shipRunner(github),
    stubRunnerFor: (stage) => stubs.runnerFor(stage),
    pr: {
      // A PR task runs the project's checks before pushing, never the review pack.
      checksOnlyVerifyRunner: verifyRunner({ git: Container.get(GIT), fs: Container.get(FS), exec: checksExec, runPack: null, stateDir: config.stateDir }),
      postVerdictRunner: postVerdictRunner({ github, truth: decisionTruth, stateDir: config.stateDir }),
    },
  });
  return { stubReason, real, checksExec, proofRig, agentDeps, shipGateProbe, runnerFor, retroFactsFor };
}
