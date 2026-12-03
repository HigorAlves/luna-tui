// Wires up which StageRunner serves which TaskState: the real agent packs (when a
// credential and the runner image are available), the host-only runners that always run
// for real, and the stub fallback.
import { FACTORY_DEFAULTS, PACKS, credentialOwner, designSettings, parityBarOf } from "@hardness/contracts";
import { checkEnv } from "../../../../packages/domain/src/verify/check-env.ts";
import { cardOf } from "../../../../packages/domain/src/shared/card-fields.ts";
import { designRefOf } from "../../../../packages/domain/src/e2e/design-ref.ts";
import type { EvidencePack, QuestionsContext, ShipContext, TaskRoute, TaskState } from "@hardness/contracts";

import type { CheckSpec, CoverageSummary, Ledger, RunSummary } from "@hardness/contracts";

import type { Config } from "../config.ts";
import { machineCredentials, removeStaleCodexTemps } from "../../../../packages/adapters/src/credentials/index.ts";
import { type Credentials } from "@hardness/application/shared";
import { EvidenceStore } from "../../../../packages/application/src/evidence/evidence-store.ts";
import { publishChosen } from "../../../../packages/application/src/evidence/evidence-publish.ts";
import type { Graph } from "../../../../packages/application/src/graph/graph.ts";
import type { Watcher } from "../../../../packages/application/src/shared/ports.ts";
import type { TruthSink } from "../../../../packages/application/src/agents/decision-truth.ts";
import type { Decide } from "../../../../packages/application/src/verify/stages/check-decide.ts";
import { mcpFactory } from "./mcp.ts";
import { type AgentDeps, type AgentExtra, agentRunners, runAgent } from "../../../../packages/application/src/build/stages/pack-runner.ts";
import { ciWatchRunner } from "../../../../packages/application/src/verify/stages/ci.ts";
import { e2eRunner, missingQaImageRunner } from "../../../../packages/application/src/e2e/stages/e2e.ts";
import { runDesignParity } from "../../../../packages/application/src/e2e/stages/design-parity.ts";
import { pairImages } from "../../../../packages/adapters/src/image/parity-pairs.ts";
import { designSpecOf } from "../../../../packages/domain/src/pipeline/stage-input.ts";
import { type EvidenceDeps, type EvidenceStageDeps, evidenceStage } from "../../../../packages/application/src/evidence/stages/evidence.ts";
import { type RetroFacts, memoryReviewRunner } from "../../../../packages/application/src/pipeline/stages/memory.ts";
import type { StageContext, StageResult, StageRunner } from "../../../../packages/application/src/shared/ports.ts";
import { type PlanDeps, planStage } from "../../../../packages/application/src/planning/stages/plan.ts";
import { type TriageSignalDeps, withTriageSignals } from "../../../../packages/application/src/planning/stages/triage-signals.ts";
import { prAddressRunner } from "../../../../packages/application/src/review/stages/pr-address.ts";
import type { Jira } from "../../../../packages/application/src/jira/jira.ts";
import { type PrReviewDeps, prReviewRunner } from "../../../../packages/application/src/review/stages/pr-review.ts";
import { videoPipeline } from "../../../../packages/application/src/evidence/stages/video.ts";
import { scanImages } from "../../../../packages/application/src/evidence/video-jobs.ts";
import { judgePrivacy } from "../../../../packages/application/src/evidence/frame-privacy.ts";
import { setupRunner } from "../../../../packages/application/src/pipeline/stages/setup.ts";
import { mergeRunner } from "../../../../packages/application/src/ship/stages/ship.ts";
import { shipWatchRunner } from "../../../../packages/application/src/ship/stages/ship-watch.ts";
import { type ReviewLoop, type ShipDecide } from "../../../../packages/application/src/ship/stages/ship-fixes.ts";
import { withBaseMerge } from "../../../../packages/application/src/ship/stages/base-merge.ts";
import { mergeRound } from "../../../../packages/application/src/ship/stages/ship-merge.ts";
import type { DeliverDeps } from "../../../../packages/application/src/ship/stages/deliver.ts";
import { type ShipMonitorDeps, shipMonitor } from "../../../../packages/application/src/ship/stages/ship-monitor.ts";
import { threadSettled } from "../../../../packages/application/src/review/stages/thread-settled.ts";
import { excerptOf, verifyRunner } from "../../../../packages/application/src/verify/stages/verify.ts";
import { loadCredential } from "../../../../packages/adapters/src/credentials/claude.ts";
import { type ApprovedBases, approvedBases } from "../../../../packages/adapters/src/fs/approved-bases.ts";
import { dockerImages } from "../../../../packages/adapters/src/docker/image-build.ts";
import { repoSlug } from "../../../../packages/adapters/src/graph/slug.ts";
import { ensureGraphReady } from "../../../../packages/application/src/graph/graph-ready.ts";
import { type RepoImageEvent, repoImages as makeRepoImages } from "../../../../packages/application/src/sandbox/repo-images.ts";
import { type RepoImageSource, repoImageSource } from "../../../../packages/application/src/sandbox/repo-image-source.ts";
import { homedir } from "node:os";
import { machineProjectSecrets } from "../../../../packages/adapters/src/credentials/project-secrets.ts";
import { PACKAGE_MANAGER_CONFIG, configFilesChanged } from "../../../../packages/application/src/sandbox/install.ts";
import { InstallFailedError, type InstallInput, type InstallOutcome, ensureInstalled } from "../../../../packages/application/src/sandbox/install.ts";
import { checkGit, dropHelperRefs, helperWorkspace, isAncestor, landPicked, pickOnto, settleLanding, takeHelperCommits } from "../../../../packages/adapters/src/git/helper.ts";
import { pickEngine } from "../../../../packages/application/src/agents/engine.ts";
import { type Grouping, withWriters, writerRoom } from "../../../../packages/application/src/build/stages/parallel-build.ts";
import { groupsOf, independent, remaining } from "../../../../packages/domain/src/planning/step-groups.ts";
import { removeNestedRepositories } from "../../../../packages/adapters/src/git/machine-repo.ts";
import { removeDiffFiles, writeDiffFiles } from "../../../../packages/application/src/review/stages/review-diff-files.ts";
import { ensureClone, inUseClones, isClone, localPrDiff, ownCommitsSince, removeClone, reviewClone, syncPrHead } from "../../../../packages/adapters/src/git/clone.ts";
import { type ProofRig, proofAppDeps } from "../../../../packages/application/src/projects/config-proof.ts";
import type { DesignBudget } from "../../../../packages/domain/src/e2e/design-budget.ts";
import type { Waiver } from "../../../../packages/domain/src/e2e/design-parity.ts";
import { sandboxSizeOf } from "../../../../packages/domain/src/shared/sandbox-bounds.ts";
import { type Trust, trustOf } from "../../../../packages/domain/src/shared/trust.ts";
import { runtimeChecker } from "../../../../packages/adapters/src/docker/runtimes.ts";
import { seccompChecker } from "../../../../packages/adapters/src/docker/seccomp.ts";
import { randomUUID } from "node:crypto";
import { resizeContainer } from "../../../../packages/adapters/src/docker/resize.ts";
import { holdingSlot } from "../../../../packages/application/src/build/checks-slots.ts";
import { runSlots } from "../../../../packages/application/src/build/run-slots.ts";
import { execInSandbox, imageExists, imageId, imageLabel, readHostCapacity, hostCapacity, removeLeftoverContainers, removeVerifyCacheVolumes, runSandbox, sandboxExecutor, setHostCapacity, setSecretsRoot } from "../../../../packages/adapters/src/docker/docker.ts";
import { setCardCacheRemover } from "../../../../packages/application/src/pipeline/worktree-release.ts";
import { removeLeftoverApps } from "../../../../packages/adapters/src/docker/app.ts";
import { openCardNetwork, openPlainNetwork, removeLeftoverNetworks } from "../../../../packages/adapters/src/docker/egress.ts";
import { startServices } from "../../../../packages/adapters/src/docker/services.ts";
import { type AppDeps, openApp, openPreview } from "../../../../packages/application/src/e2e/app-session.ts";
import { type EgressPolicy, blockedPayloads } from "../../../../packages/application/src/sandbox/egress-policy.ts";
import { buildEgress } from "./egress.ts";
import { PackRuns, type PackRunsDeps } from "../../../../packages/application/src/agents/pack-runs.ts";
import { PolicyStore } from "../../../../packages/application/src/projects/policy.ts";
import { keepFolder } from "../../../../packages/application/src/sandbox/kept-sandboxes.ts";
import { hostBaselineWorkspace, hostFreshWorkspace, publishBranch } from "../../../../packages/adapters/src/git/clone.ts";
import { at } from "../../../../packages/adapters/src/git/machine-repo.ts";
import { repoPrivateOf } from "../../../../packages/application/src/e2e/design-publish.ts";
import { probeBaseConflict, changedPaths, changedSince, diffSince, fileAtRev, diffNameStatus, originSlugOf, dirtyFiles, gitIdentity, blobsAtRepo, branchBase, commitAll, currentBranch, headCommit, lockfilesAt, nestedLockfilesAt, restoreFiles, readCommitDiff, resetWorktree, stagePending } from "../../../../packages/adapters/src/git/worktree.ts";
import { HOST_GIT } from "@hardness/domain/shared";
import { checkpointPush } from "../../../../packages/application/src/pipeline/stages/checkpoint.ts";
import { judgeRedCheck } from "../../../../packages/application/src/build/stages/build-watch.ts";
import { type SweepOutcome, runChecks, runSweep, sweepMemoriesOf } from "../../../../packages/application/src/verify/stages/sweep.ts";
import { confirmOnBase } from "../../../../packages/application/src/verify/stages/sweep-baseline.ts";
import { baseAnswerStore } from "../../../../packages/adapters/src/fs/base-answer-store.ts";
import { ensurePrepared, withPrepare } from "../../../../packages/application/src/sandbox/prepare.ts";
import { noIdentityDetail } from "../../../../packages/application/src/verify/env-broken.ts";
import { rmSync } from "node:fs";
import { appendFile, mkdir } from "node:fs/promises";
import { basename, join, resolve, sep } from "node:path";
import { readRegularFile } from "../../../../packages/adapters/src/fs/bounded.ts";
import { testExcerpt } from "../../../../packages/domain/src/planning/test-excerpt.ts";
import { readRepoCommands } from "../../../../packages/application/src/verify/repo-commands.ts";
import { reproduceChecksOf, withReproduce } from "../../../../packages/application/src/verify/reproduce-checks.ts";
import { buildTestsStep } from "../../../../packages/application/src/build/stages/build-tests.ts";
import { exec } from "../../../../packages/adapters/src/process/exec.ts";
import { type GitHub, noTokenGitHub } from "../../../../packages/application/src/shared/github.ts";
import { type ComplianceDeps } from "../../../../packages/application/src/review/stages/compliance-review.ts";
import { type DocsDriftDeps } from "../../../../packages/application/src/verify/stages/docs-drift.ts";
import { sharedWiki } from "../../../../packages/adapters/src/git/wiki.ts";
import { type ShipGateProbe, shipGateProbe } from "../../../../packages/application/src/ship/ship-gate-probe.ts";

/** What the designer agents' stages ask the pipeline (RFC 0013): the card's design budget now, and whether a person turned design off for it. */
export interface DesignDecisions {
  budget?: (taskId: string) => Promise<DesignBudget>;
  cardOff?: (taskId: string) => Promise<boolean>;
  /** The findings a person waived on a card (their `design.waived` rows: id and hash): a later round that raises the same difference again keeps it waived. */
  waived?: (taskId: string) => Promise<Waiver[]>;
  /** The shas the machine picked onto a card's branch for the ui-designer on earlier runs (its own `build.helper_picked` rows). */
  picked?: (taskId: string) => Promise<string[]>;
}

export interface RealStagesResult {
  /** Why every stage is a stub (no Claude credential, no runner image, no egress image), for `GET /health`; null when stages are real, and when agents are off on purpose (`MACHINE_AGENTS=off`). */
  stubReason: string | null;
  real: Partial<Record<TaskState, StageRunner>>;
  /** Resolves a merge conflict with the addressing pack and proves it with the project's checks (`mergeRound`): the delivering stage takes it, the ship watch has its own copy of the same loop; absent when stages are stubs. */
  resolveConflicts?: DeliverDeps["resolveConflicts"];
  /** The verifying stage's review pack, or null when agents are off; `main.ts` passes this
   *  straight into `verifyRunner({ runPack: verifyPack, ... })`. */
  verifyPack: ((context: StageContext, extra?: { blastRadius?: string[]; coverage?: CoverageSummary; image?: string }) => Promise<StageResult>) | null;
  /** The card's CI-reproduce checks (`reproduceChecksOf`), which `main.ts` adds to Verify's list for each run; none when stages are stubs. */
  reproduceChecks: (context: StageContext) => Promise<CheckSpec[]>;
  /** Runs a project's checks inside the runner image; null when stages are stubs. */
  checksExec: ReturnType<typeof sandboxExecutor> | null;
  /** Where a luna.yaml is proven: a throwaway clone and the browser run's app start; null when stages are stubs. */
  proofRig: ProofRig | null;
  /** What any pack run outside the pipeline needs (the Slack inbox's triage, Jira intake): the image,
   *  the credentials, the state dir, the worktrees dir and each repo's luna.yaml; null when agents are off or something is missing. */
  agentDeps: { egress?: EgressPolicy; image: string; approvals: ApprovedBases; repoImages: ReturnType<typeof makeRepoImages>; imageSource: RepoImageSource; imageEvents: ImageEventSink; repoImageOf: (repoPath: string, signal?: AbortSignal) => Promise<string>; credentials: Credentials; stateDir: string; worktreesDir: string; policies: PolicyStore } | null;
  /** What `Pipeline.tick` asks of an open release question (merged, withdrawn, kept); null when stages are stubs. */
  shipGateProbe: ShipGateProbe | null;
  /** The compliance review beside the review and Verify packs: the repo's regimes, its wiki's control pages and the pack's run; null when stages are stubs. */
  compliance: ComplianceDeps | null;
  /** The docs-drift pack's run, beside Verify; null when stages are stubs. */
  docsDrift: DocsDriftDeps | null;
}

/** Why the runner image cannot give a run its own network and proxy (it was built before the egress proxy went in), or null. */
export async function egressImageProblem(image: string, label: (image: string, name: string) => Promise<string | null> = imageLabel): Promise<string | null> {
  return (await label(image, "dev.hardness.egress")) === null ? `image ${image} has no egress proxy (label dev.hardness.egress): rebuild it with pnpm runner:build` : null;
}

/** What the retro reads about a task: the last implementing ledger and every earlier run. */
export type TaskHistory = (taskId: string) => Promise<{ ledger: Ledger | null; runs: RunSummary[] }>;

/** Where a repository image's events go: the machine's pipeline, bound once it exists (until then, the log). */
export interface ImageEventSink {
  sink: (event: RepoImageEvent) => void;
}

/** Every stage a stub: what `buildRealStages` returns when it cannot run agents, with the reason (null for `MACHINE_AGENTS=off`, which is a choice). */
const stubbed = (stubReason: string | null): RealStagesResult => ({ stubReason, real: {}, verifyPack: null, reproduceChecks: async () => [], checksExec: null, proofRig: null, agentDeps: null, shipGateProbe: null, compliance: null, docsDrift: null });

/** Real agents for Triage and Implementer when everything they need is there; stubs otherwise. */
export async function buildRealStages(
  config: Config,
  watcher: Watcher,
  latestE2e: EvidenceDeps["latestE2e"],
  policies: PolicyStore = new PolicyStore(),
  history?: TaskHistory,
  github: GitHub = noTokenGitHub(),
  /** Each engine's credential, gated by what the machine holds back; defaults to the credentials alone. */
  engineCredentials: Credentials = machineCredentials(),
  /** Triage's first read of a ticket with no signals; `classify` is bound late, once PackRuns exists. */
  triageSignals?: TriageSignalDeps,
  /** The plan stage's decisions (coverage, plan check, risk): `decide` is bound late, once PackRuns exists; null runs the stage without them. */
  planDecisions?: { decide: PlanDeps["decide"]; size?: { decide: NonNullable<PlanDeps["size"]>["decide"]; similar?: NonNullable<PlanDeps["size"]>["similar"] }; split?: { decompose: NonNullable<PlanDeps["split"]>["decompose"]; check: NonNullable<PlanDeps["split"]>["check"]; depthOf?: NonNullable<PlanDeps["split"]>["depthOf"]; via?: NonNullable<PlanDeps["split"]>["via"] } },
  /** The machine's code graphs, mounted read-only in every stage; `ensure` asks for a first build of a repo with none. */
  graphs?: { graph: Graph; ensure: (repoPath: string) => void; rebuild?: (repoPath: string) => void },
  /** Build's checks (red_check, scope_check): `decide` is bound late, once PackRuns exists; null runs Build without them. */
  buildDecisions?: { decide: Decide | null; /** Build's budget now, read between a failed sweep's fix runs: bound once the pipeline exists. */ budget?: (taskId: string) => Promise<{ spent: boolean; minutesLeft: number }> },
  /** Verify's decisions (finding_classify, e2e_failure_cause), bound late like the others; null runs e2e without the failure cause. */
  verifyDecisions?: { decide: Decide | null; lastRed?: (taskId: string) => Promise<{ recordId: string; job: string } | null> },
  /** Evidence: the task's latest stage finishes, the pack's save and the format decision (`decide` bound late, once PackRuns exists; null picks captures or text). */
  evidenceDeps: { latestFinish: EvidenceStageDeps["latestFinish"]; reports?: EvidenceStageDeps["reports"]; save: EvidenceStageDeps["save"]; load: (taskId: string) => Promise<EvidencePack | null>; decisions: { decide: EvidenceStageDeps["decideFormat"] } } = {
    latestFinish: async () => null,
    load: async () => null,
    save: async () => {},
    decisions: { decide: null },
  },
  /** Ship's review-loop decisions (event_class, comment_intent, fix_scope, evidence_valid): `decide` is bound late, once PackRuns exists; null sends every review event to a person. */
  shipDecisions: { decide: ShipDecide | null } = { decide: null },
  /** The retro's predicted-against-actual facts for a task, computed by the machine; absent, the retro runs without them and without worth_learning. */
  retroFacts?: (taskId: string) => Promise<RetroFacts | null>,
  /** Told what the stages learn about a decision after the fact (RFC 0005 wave 7); absent keeps nothing. */
  truth?: TruthSink,
  /** The board search triage's agent may ask for; absent, `card_search` answers nothing. */
  cards?: AgentDeps["cards"],
  /** What a stacked card's workspace is cut from (`Pipeline.baseOf`) and the base it drops (`Pipeline.clearBase`). */
  stack?: { baseFor: NonNullable<AgentDeps["baseFor"]>; clearBase: NonNullable<AgentDeps["clearBase"]>; /** The checklist's and the merge rule's view of the parent. */ facts: NonNullable<ShipMonitorDeps["stack"]>["facts"]; defaultBranch: NonNullable<ShipMonitorDeps["stack"]>["defaultBranch"]; /** Whether another open card is stacked on a card (its branch is kept). */ hasChildren?: (id: string) => Promise<boolean> },
  /** The token economy: what each run starts with; absent, a run gets none. */
  economy?: AgentDeps["economy"],
  /** The Jira site of a repository (the review route reads the tickets a PR names); null or absent gives the reviewer none. */
  jira?: ((repoPath: string | null) => Promise<{ site: string; jira: Jira } | null>) | null,
  /** What the review route links a PR to (the board's cards, the Jev fallback, where the links are kept); absent, only the keys a PR names are read. */
  reviewLinks?: PrReviewDeps["links"],
  /** The designer agents' budget and a card's "design off" (RFC 0013), bound once the pipeline exists; absent, no budget applies and design stays on. */
  designDecisions?: DesignDecisions,
  /** What ends a pass of the ship watch and of the CI watch. */
  githubWatch?: Pick<ShipMonitorDeps, "fence">,
): Promise<RealStagesResult> {
  if (!config.agents) {
    console.log("agents off (MACHINE_AGENTS=off): every stage is a stub");
    return stubbed(null);
  }
  // Every pack defaults to a Claude engine, so without Claude's credential nothing runs for real.
  if (!(await loadCredential())) {
    console.warn("no Claude credential in ~/.config/hardness: every stage is a stub");
    return stubbed("no Claude credential in ~/.config/hardness");
  }
  if (!(await imageExists(config.runnerImage))) {
    console.warn(`image ${config.runnerImage} is missing (pnpm runner:build): every stage is a stub`);
    return stubbed(`image ${config.runnerImage} is missing (pnpm runner:build)`);
  }
  const noProxy = config.egress.enabled ? await egressImageProblem(config.runnerImage) : null;
  if (noProxy) {
    console.warn(`${noProxy}: every stage is a stub`);
    return stubbed(noProxy);
  }
  const removed = await removeLeftoverContainers();
  if (removed > 0) console.log(`removed ${removed} leftover stage container(s)`);
  const removedApps = await removeLeftoverApps();
  if (removedApps > 0) console.log(`removed ${removedApps} leftover app container(s)`);
  const removedNetworks = await removeLeftoverNetworks();
  if (removedNetworks > 0) console.log(`removed ${removedNetworks} leftover stage network(s)`);
  // A machine that died mid-write-back left its temp copy of the Codex login beside the real one.
  const temps = await removeStaleCodexTemps();
  if (temps > 0) console.log(`removed ${temps} stale Codex login temp file(s)`);
  const qaImage = await imageExists(config.runnerQaImage);
  if (!qaImage) {
    console.warn(`image ${config.runnerQaImage} is missing (pnpm runner-qa:build): e2e will be skipped`);
  }
  // The video image carries the narration, card, compose and measure tools; without it video degrades to captures with a note.
  const videoImage = await imageExists(config.runnerVideoImage);
  if (!videoImage) console.warn(`image ${config.runnerVideoImage} is missing (pnpm runner-video:build): Evidence will not make a video`);
  // A project's own checks run in the stage image too: what implementing installed there
  // (node_modules with Linux binaries, a Go cache) does not run on the host.
  // Each repository's image: the machine's, or one built from the base its own luna.yaml names. Checks are given the repository
  // explicitly (`repoPath` in the exec options), never guess it from a folder.
  const imageEvents: ImageEventSink = { sink: (event) => console.warn(`repository image: ${JSON.stringify(event)}`) };
  const approvals = approvedBases(config.stateDir);
  // luna.yaml's base, else the devcontainer's image, both read from the user's checkout; its `containerEnv` reaches the repo's own commands only.
  const imageSource = repoImageSource({ policies, machinePolicy: config.sandboxPolicy });
  const containerEnvOf = async (repoPath: string) => (await imageSource.for(repoPath)).containerEnv;
  const repoImages = makeRepoImages({
    machineImage: config.runnerImage,
    imageOf: async (repoPath) => {
      const source = await imageSource.for(repoPath);
      return { base: source.base, dockerfile: source.dockerfile };
    },
    toolchainsOf: async (repoPath) => (await policies.for(repoPath)).toolchains,
    slugOf: repoSlug,
    docker: dockerImages(),
    approvals,
    onEvent: (event) => imageEvents.sink(event),
  });
  const egress = buildEgress(config, policies);
  // A project's secrets: the machine's store (set from Luna), the owner's old files imported once.
  const secrets = machineProjectSecrets(config.credentialsDir, (repoPath) => policies.settings.keyOf(repoPath), homedir());
  // The secret files of a check, a seed, a deploy and the app live under the state dir (the host daemon mounts them, also when the machine is a container); a killed machine leaves none behind.
  setSecretsRoot(join(config.stateDir, "run-secrets"));
  // What the Docker host has, read once: no container is asked for more than it can give (docker.ts `sandboxLimits`). Unread, every size stays as asked.
  setHostCapacity(await readHostCapacity());
  // Verify's own check cache volumes go with their card's workspace.
  setCardCacheRemover((cardPath) => removeVerifyCacheVolumes(cardPath));
  rmSync(join(config.stateDir, "run-secrets"), { recursive: true, force: true });
  // ... the real token or a secret file a killed run left in its own folder goes too, but in recover(), which knows which runs still have a container.
  const sandboxChecks = sandboxExecutor({
    secrets,
    machine: config.runnerImage,
    imageOf: async (repoPath) => (await repoImages.ensure(repoPath)).image,
    containerEnvOf,
    ...(egress ? { egress: (repoPath: string | undefined) => egress.for({ repoPath: repoPath ?? null, kind: "check" }) } : {}),
    // A check container reads the repository's own size, as a stage does (the limit carried from 11a).
    limitsOf: async (repoPath, trust) => {
      return sandboxSizeOf(await policies.for(repoPath ?? null), trust);
    },
  });
  // The machine installs from the lockfile before a stage that writes, and before a check on a card's workspace (Verify's fresh one included).
  const installOnly = (input: InstallInput): Promise<InstallOutcome> =>
    ensureInstalled({ stateDir: config.stateDir, policies, containerEnvOf, repoImages, imageId, lockfilesAt, nestedLockfilesAt, exec: execInSandbox, ...(egress ? { egress } : {}), removeNested: removeNestedRepositories, dirtyFiles, restoreFiles, configChanged: (i) => configFilesChanged({ cardBlobs: (w, c, names) => lockfilesAt(w, c, names), userBlobs: (r, c, names) => blobsAtRepo(r, c, names), baseOf: (w, r) => branchBase(w, r) }, i) }, input);
  // After a successful install, the repository's own `sandbox.prepare` commands run once in the same clone (application/prepare.ts); none set, nothing runs.
  const install = withPrepare(installOnly, (input) => ensurePrepared({ stateDir: config.stateDir, policies, containerEnvOf, repoImages, exec: execInSandbox, ...(egress ? { egress } : {}), removeNested: removeNestedRepositories, dirtyFiles, restoreFiles }, input));
  const installFor = async (options: { repoPath?: string; cwd?: string; trust?: Trust; signal?: AbortSignal }): Promise<void> => {
    if (options.repoPath && options.cwd && isClone(options.cwd)) {
      const installed = await install({ taskId: "_checks", repoPath: options.repoPath, workspace: options.cwd, commit: await headCommit(options.cwd), ...(options.trust ? { trust: options.trust } : {}), ...(options.signal ? { signal: options.signal } : {}) });
      if (!installed.ok) throw new InstallFailedError(installed.detail);
    }
  };
  // The host's run slots (RFC 0014, `MACHINE_RUN_SLOTS`): one keeper for every Build container and every command of the machine's own checks.
  const slotKeeper = runSlots({ slots: config.runSlots });
  const slotOf = (options: { cwd?: string; repoPath?: string; timeoutMs?: number; signal?: AbortSignal }) => ({ card: options.cwd ?? options.repoPath ?? "checks", ...(options.timeoutMs ? { timeoutMs: options.timeoutMs } : {}), ...(options.signal ? { signal: options.signal } : {}) });
  const checksExec: typeof sandboxChecks = Object.assign(
    // Each command of the machine's own checks (a sweep step, a Verify check, the base comparison, the merge round's check, an install in a clean copy) holds one slot, install included.
    (command: string, args: string[], options: Parameters<typeof sandboxChecks>[2] = {}) =>
      holdingSlot(slotKeeper, slotOf(options), async () => {
        await installFor(options);
        return sandboxChecks(command, args, options);
      }),
    {
      // A pass of checks shares one set of services; each check still installs first, as above.
      session: async (opened: Parameters<typeof sandboxChecks.session>[0]) => {
        const session = await sandboxChecks.session(opened);
        return {
          exec: (command: string, args: string[], options: Parameters<typeof session.exec>[2] = {}) =>
            holdingSlot(slotKeeper, slotOf(options), async () => {
              await installFor(options);
              return session.exec(command, args, options);
            }),
          close: session.close,
        };
      },
    },
  );
  // The app the browser run drives (`verify.e2e.start`): the repository's image, its own network with the check list, never the agent's.
  const appDeps: AppDeps = {
    policies,
    imageFor: async (repoPath, taskId) => (await repoImages.ensure(repoPath, undefined, taskId)).image,
    containerEnvOf,
    install,
    ...(egress ? { egress } : {}),
    secrets,
    openCardNetwork,
    openPlainNetwork,
    startServices,
    exec: execInSandbox,
    docker: (args, options) => exec("docker", args, options ?? {}),
    checkRuntime: runtimeChecker(exec),
    checkSeccomp: seccompChecker(exec),
  };
  // Where a luna.yaml is proven (the setup stage's proposal, `POST /repos/config/prove`): a throwaway clone made as a card's workspace is, never
  // the person's checkout (a check's install wrote Linux binaries into one), and the app started by the browser run's own `openApp`, on the
  // file being proven (its services, its start command, its egress list over the machine's).
  const proofRig: ProofRig = {
    workspace: async (repoPath) => {
      const id = randomUUID().slice(0, 8);
      const path = join(config.worktreesDir, basename(repoPath), `luna-proof-${id}`);
      await ensureClone(repoPath, { path, branch: `luna-proof/${id}` });
      return { path, close: async () => removeClone(path) };
    },
    app: async ({ repoPath, workspace, config: file, signal }) => {
      const started = Date.now();
      const blocked: string[] = [];
      // The file may be a model's proposal: its sandbox is held within the machine's policy like a repo's.
      const proofDeps: AppDeps = proofAppDeps(appDeps, file, config.sandboxPolicy);
      const opened = await openApp(proofDeps, {
        taskId: `proof-${randomUUID()}`,
        repoPath,
        workspace,
        commit: await headCommit(workspace),
        attempt: 1,
        signal,
        onBlocked: (_step, rows) => {
          for (const row of rows) if (row.reason === "not_listed") blocked.push(`${row.host}:${row.port}`);
        },
      });
      if (opened.ok) await opened.close();
      const seconds = Math.round((Date.now() - started) / 1000);
      if (opened.ok) return { ok: true, seconds, refused: [...new Set(blocked)] };
      const detail = opened.detail as { reason?: unknown; error?: unknown; message?: unknown; logTail?: unknown };
      const reason = [detail.reason, detail.error, detail.message].find((v): v is string => typeof v === "string") ?? "the app did not start";
      return { ok: false, seconds, reason, ...(typeof detail.logTail === "string" ? { logTail: detail.logTail } : {}), refused: [...new Set(blocked)] };
    },
  };
  // Each stage gets only its own engine's credential, read when the stage starts.
  const credentials = engineCredentials;
  // A card waits for its repository's graph before triage or the plan reads it (graph-ready.ts).
  const graphReady = graphs ? (input: Parameters<typeof ensureGraphReady>[1]) => ensureGraphReady({ graph: graphs.graph, policies }, input) : undefined;
  const deps = {
    image: config.runnerImage,
    ...(egress ? { egress } : {}),
    install,
    hostCapacity,
    // A Build container's commands hold a lease in the same keeper, and the container is raised and lowered by `docker update` through the id this machine recorded for it.
    runSlots: { keeper: slotKeeper, resize: (container: string, size: { cpu: number; memoryGb: number }) => resizeContainer(container, size, { host: hostCapacity() }) },
    secrets,
    repoImages,
    imageId,
    qaImage: config.runnerQaImage,
    ...(videoImage ? { videoImage: config.runnerVideoImage } : {}),
    credentials,
    worktreesDir: config.worktreesDir,
    stateDir: config.stateDir,
    // The MCP servers a pack may bridge (RFC 0013): one client per stage run.
    mcpFor: mcpFactory(config).mcpFor,
    mcpUntrusted: config.mcp.untrusted,
    // The implementer's ui-designer helper reads the design budget, a card's "design off" and the earlier picks at call time (bound late in main.ts).
    design: designDecisions,
    // The helper's pick needs git 2.40: the check runs once, the first time a run asks.
    gitProblem: (() => { let problem: Promise<string | null> | undefined; return () => (problem ??= checkGit()); })(),
    watcher,
    exec: checksExec,
    hostExec: exec,
    get decide() {
      return buildDecisions?.decide ?? null;
    },
    truth: truth ?? null,
    ...(cards ? { cards } : {}),
    ...(stack ? { baseFor: stack.baseFor, clearBase: stack.clearBase } : {}),
    policies,
    history,
    ...(graphs ? { graph: graphs.graph, ensureGraph: graphs.ensure, graphReady } : {}),
    ...(economy ? { economy } : {}),
  };
  const verifyPack = (context: StageContext, extra?: { blastRadius?: string[]; coverage?: CoverageSummary; image?: string }) =>
    runAgent(deps, context, "verifying", { ...(extra?.blastRadius?.length ? { blastRadius: extra.blastRadius } : {}), ...(extra?.coverage ? { coverage: extra.coverage } : {}), ...(extra?.image ? { image: extra.image } : {}) });
  const agents = agentRunners(deps);
  const publishByPolicy = publishChosen(async (repoPath) => (await policies.for(repoPath)).factory.evidence.storage);
  const saveEvidence = (taskId: string, pack: EvidencePack) => evidenceDeps.save(taskId, { evidence: pack });
  const evidenceStore = new EvidenceStore(config.stateDir);
  /** The card's CI-reproduce checks (`reproduceChecksOf`): from the machine's stored ci_watch result, checked again against the repository's own commands, one `ci.reproduce_dropped` event for each that no longer validates. */
  const reproduceFor = (context: StageContext) =>
    reproduceChecksOf(
      { latest: (taskId) => evidenceDeps.latestFinish(taskId, "ci_watch"), commands: async (repoPath) => readRepoCommands(repoPath, ((await policies.for(repoPath)).checks ?? []).map((c) => c.run)) },
      context.task,
      async (kind, payload) => void (await context.emit?.(kind, payload).catch(() => {})),
    );
  /** The project's checks over what changed since `since` (a commit the machine read): luna.yaml's list, no review pack. */
  const deltaChecks = (context: StageContext, since: string, base?: string) =>
    verifyRunner({
      exec: checksExec,
      runPack: null,
      stateDir: config.stateDir,
      // A red check is asked again on the base: a merge round names the base's own tip, a fix the commit the branch left. A merge round asks the
      // branch's head from before the merge too (`since`): what the branch already failed on is not the merge's (DISC-53: the card's own lint).
      baseline: { ...hostBaselineWorkspace, ...(base ? { base: async () => base, also: async () => since } : {}) },      policy: async (repoPath) => {
        const { checks, services, decisions, factory } = await policies.for(repoPath);
        return { checks, services, decisions, verify: factory.verify };
      },
      changedPaths: (worktreePath) => changedSince(exec, worktreePath, since),
    })(context);
  /** The review loop: the decisions bind late; the sub-runs are the same packs the stages run, on the task's own worktree. The ship watch and the delivering stage's conflict resolution share it. */
  const reviewLoop: ReviewLoop = {
    get decide() {
      return shipDecisions.decide;
    },
    runPack: (pack, subContext, extra) => {
      if (pack === "pr_reply") return runAgent(deps, subContext, "pr_reply", { ship: extra as ShipContext });
      const more = extra as { threads?: AgentExtra["threads"]; baseCommit?: string; ci?: AgentExtra["ci"]; install?: false };
      return runAgent(deps, subContext, pack, { ...(more.threads ? { threads: more.threads } : {}), ...(more.baseCommit ? { baseCommit: more.baseCommit } : {}), ...(more.ci ? { ci: more.ci } : {}), ...(more.install === false ? { install: false as const } : {}) });
    },
    checks: deltaChecks,
    // Before the machine resolves a thread it answered: a confident yes on the code, read at call time (the decisions bind late); anything else leaves it open.
    settled: (input) =>
      threadSettled({
        decide: verifyDecisions?.decide ?? null,
        git: { fileAt: fileAtRev, diffSince: (worktree, since) => diffSince(worktree, since), commitDiff: async (worktree, sha) => (await readCommitDiff(worktree, sha).catch(() => null))?.diff ?? null },
        readNow: (worktree, path, line) => excerptOf(worktree, { path, line, severity: "nit", title: "", body: "", confidence: 1 }),
        decisions: async (repoPath) => (repoPath ? (await policies.for(repoPath)).decisions : {}),
      })(input),
    // A fix is made on a fresh clone at the PR's head and comes back as a fast-forward.
    fresh: { ...hostFreshWorkspace, keep: (path: string, taskId: string, runId: string) => keepFolder({ stateDir: config.stateDir, taskId, runId, path }) },
  };
  // The compliance review runs beside the review and Verify packs on the repo's declared regimes, with its wiki's control pages.
  const compliance: ComplianceDeps = {
    regimes: async (repoPath) => (repoPath ? ((await policies.for(repoPath)).compliance ?? []) : []),
    wiki: sharedWiki(config.stateDir),
    run: (subContext, review, context, mounts) => runAgent(deps, subContext, "compliance_review", { ...(review ? { review } : {}), compliance: context, ...(mounts?.length ? { mounts: [...mounts] } : {}) }),
  };
  // The docs-drift note runs beside Verify's review, on every repo that has docs.
  const docsDrift: DocsDriftDeps = { run: (subContext, drift) => runAgent(deps, subContext, "docs_drift", { docsDrift: drift }) };
  // How a plan's steps fall into groups (RFC 0014).
  const stepGrouping: Grouping = { groupsOf, remaining, independent };
  // Build's parallel phase (parallel-build.ts) around the ordinary implementing run.
  const buildWithWriters = (implement: Parameters<typeof withWriters>[0]) =>
    withWriters(implement, {
      settings: async (repoPath) => {
        const { build } = (await policies.for(repoPath)).factory;
        return { writers: build.writers, parallelMinSteps: build.parallel_min_steps };
      },
      grouping: stepGrouping,
      room: async ({ task, engine }, writers) => {
        if (await deps.gitProblem?.().catch(() => "unknown")) return { writers: 1, why: "git_too_old" };
        const policy = await policies.for(task.repoPath);
        const runs = engine ?? (await pickEngine(deps.credentials, PACKS.implementing, task.stages ?? null, policy.engines, task.repoPath)).engine;
        const { writing } = policy.factory.sandbox;
        // A Codex login is held by one run at a time: a second writer would wait for the first.
        return writerRoom({ writers, size: sandboxSizeOf(policy, trustOf(task)), host: hostCapacity(), writing: writing.cpu !== null || writing.memory_gb !== null, exclusiveLogin: credentialOwner(runs) === "codex" });
      },
      ledger: async (taskId) => (await history?.(taskId))?.ledger ?? null,
      identity: gitIdentity,
      runWriter: (context, extra) => runAgent(deps, context, "implementing", extra),
      workspaces: helperWorkspace,
      git: { tip: headCommit, dirty: dirtyFiles, isAncestor, takeHelperCommits, pickOnto, landPicked, settleLanding, dropHelperRefs },
      landed: async (context) => {
        const { repoPath, worktreePath, branch } = context.task;
        if (!repoPath || !worktreePath || !branch) return;
        const shown = await publishBranch(repoPath, worktreePath, branch);
        if (!shown.ok) await context.note?.(shown.note).catch(() => {});
        await checkpointPush({ exec, branch, cwd: worktreePath, follows: "green", signal: context.signal, tip: () => headCommit(worktreePath), ...(context.emit ? { emit: context.emit } : {}), ...(context.note ? { note: context.note } : {}) });
      },
    });
  // What each card's sweeps found, by commit and check set: a round that ends on a commit already swept is answered from it.
  const sweepMemories = sweepMemoriesOf();
  const real: Partial<Record<TaskState, StageRunner>> = {
    ...agents,
    // Build: a tests step (one failing, tagged test per scenario, committed by the machine) runs before the implementer.
    implementing: buildTestsStep({
      // The command a CI finding of this card reproduced with is one more check of its Build: it failed in CI and must pass (listed in Build's input, run by the sweep).
      implement: buildWithWriters(async (context, extra) => runAgent(deps, context, "implementing", { ...extra, ...(await reproduceFor(context).then((checks) => (checks.length > 0 ? { reproduceChecks: checks } : {}))) })),
      runWriter: (context, extra) => runAgent(deps, context, "build_tests", extra.plan ? { plan: extra.plan } : {}),
      judgeRed: async (check, repoPath, waive) => {
        const policy = repoPath ? await policies.for(repoPath) : null;
        return judgeRedCheck(buildDecisions?.decide ?? null, check, repoPath, policy?.decisions ?? {}, undefined, waive);
      },
      // The user's checkout is the source, never the card's folder: a card cannot turn its own scenario into a check.
      repoCommands: async (repoPath) => readRepoCommands(repoPath, ((await policies.for(repoPath)).checks ?? []).map((c) => c.run)),
      readTest: async (worktree, file, scenario) => {
        // The path is a tagged file git named in the diff: it stays inside the worktree, and a link or a big file is never read.
        const path = resolve(worktree, file);
        if (path !== worktree && !path.startsWith(`${worktree}${sep}`)) return null;
        return testExcerpt(await readRegularFile(path, 512 * 1024), scenario);
      },
      budget: async (context) => (buildDecisions?.budget ? buildDecisions.budget(context.task.id) : undefined),
      sweep: async (context) => {
        const { task } = context;
        if (!task.worktreePath || !task.repoPath) return { status: "skipped", ran: [], failed: [], note: "there was no worktree to sweep" };
        // Read once per sweep from the machine's stored ci_watch result and checked again now: the sweep and its base comparison see the same list.
        const reproduced = await reproduceFor(context);
        const onBlocked = (_check: string, rows: Parameters<typeof blockedPayloads>[0]) => void Promise.all(blockedPayloads(rows, "check").map((payload) => context.emit?.("sandbox.egress_blocked", payload))).catch(() => {});
        const swept = await runSweep(
          {
            exec: checksExec,
            host: hostCapacity,
            gitIdentity,
            changedPaths: changedPaths,
            impact: async (repoPath, files) => {
              const found = graphs ? await graphs.graph.impact(repoPath, files) : null;
              return found ? [...found.importers, ...found.dependents, ...found.tests] : [];
            },
            policy: async (repoPath) => {
              const policy = await policies.for(repoPath);
              return { checks: withReproduce(policy.checks, reproduced), services: policy.services, wholeSuiteMinutes: policy.factory.build.regression_full_suite_minutes };
            },
          },
          { worktree: task.worktreePath, repoPath: task.repoPath, trust: trustOf(task), signal: context.signal, env: checkEnv(process.env), onBlocked, reuse: { head: await headCommit(task.worktreePath).catch(() => `unknown-${Date.now()}`), memory: sweepMemories.for(task.id), run: context.runId } },
        );
        // What the sweep ends as for this commit is remembered below, after the base comparison; a sweep that was only answered from memory is not run or remembered again.
        const remember = (outcome: SweepOutcome): SweepOutcome => {
          if (swept.key && !swept.reused && outcome.status !== "skipped" && !outcome.aborted && !outcome.escalated && !outcome.missingTool && !outcome.environmental?.length) sweepMemories.for(task.id).remember(swept.key, outcome, context.runId);
          return outcome;
        };
        if (swept.reused) return swept;
        // The sweep's full log (each command, its exit and output) goes in the run's folder: a failure Build cannot read is still on record (DISC-53).
        if (swept.log?.length) {
          const dir = join(config.stateDir, "runs", context.runId);
          await mkdir(dir, { recursive: true }).then(() => appendFile(join(dir, "sweep.log"), `=== ${new Date().toISOString()}\n${swept.log!.join("\n")}\n`)).catch(() => {});
        }
        // A failing check is asked again on the base, in a fresh clone the machine installs: one that fails there the same way is the repository's
        // own and does not block Build (sweep-baseline.ts).
        if (swept.status !== "failed" || !task.branch) return remember(swept);
        const policy = await policies.for(task.repoPath);
        const worktree = task.worktreePath;
        const repoPath = task.repoPath;
        const branch = task.branch;
        const confirmed = await confirmOnBase(swept, {
          checks: withReproduce(policy.checks, reproduced) ?? [],
          // What the base answered is kept on the machine's disk and shared with Verify's comparison (adapters/fs/base-answer-store.ts).
          answers: {
            cache: baseAnswerStore(config.stateDir).forRepo(repoPath),
            image: (await repoImages.ensure(repoPath, undefined, task.id).catch(() => null))?.image ?? "",
            onAnswer: (answer) => void context.emit?.("build.base_answer", answer).catch(() => {}),
          },
          base: () => branchBase(worktree, repoPath),
          clone: (sha) => hostBaselineWorkspace.clone(worktree, branch, `${context.runId}-sweepbase`, sha),
          remove: (path) => hostBaselineWorkspace.remove(path),
          run: (commands, cwd) => runChecks({ commands, exec: checksExec, cwd, signal: context.signal, env: checkEnv(process.env), services: policy.services, repoPath, trust: trustOf(task), stage: "implementing", timeoutMs: 30 * 60_000, onBlocked }),
        });
        if ("redOnBase" in confirmed && confirmed.redOnBase?.length) await context.emit?.("build.sweep_red_on_base", { checks: confirmed.redOnBase, base: confirmed.base ?? null }).catch(() => {});
        return remember(confirmed);
      },
      checkpoint: async (context, worktree, follows) => {
        if (!context.task.branch) return;
        await checkpointPush({ exec, branch: context.task.branch, cwd: worktree, follows, signal: context.signal, tip: () => headCommit(worktree), ...(context.emit ? { emit: context.emit } : {}), ...(context.note ? { note: context.note } : {}) });
        // The machine's own commit (the tests step) shows in the user's repository like the agent's.
        if (context.task.repoPath) {
          const shown = await publishBranch(context.task.repoPath, worktree, context.task.branch);
          if (!shown.ok) await context.note?.(shown.note).catch(() => {});
        }
      },
      holdout: async (repoPath) => (await policies.for(repoPath)).holdoutCases,
      git: {
        head: headCommit,
        pending: stagePending,
        commit: async (path, subject, body) => {
          // Without an identity git refuses with "empty ident name"; say what the machine lacks instead.
          if (!(await gitIdentity(path))) throw new Error(String(noIdentityDetail(path).reason));
          const sha = await commitAll(path, `${subject}\n\n${body}`);
          if (!sha) throw new Error("the tests step has nothing to commit");
          return sha;
        },
        reset: resetWorktree,
        readCommit: readCommitDiff,
        branch: currentBranch,
      },
    }),
    // The shared object is bound late (main.ts sets its classifier once PackRuns exists), so the council is added to it, not to a copy.
    ...(triageSignals && agents.triage ? { triage: withTriageSignals(agents.triage, Object.assign(triageSignals, { council: triageSignals.council ?? ((subContext: StageContext, questions: QuestionsContext) => runAgent(deps, subContext, "question_council", { questions })) })) } : {}),
    // The plan stage runs in test_design: the planner, the test designer, then three decisions, each pack a sub-run.
    test_design: planStage({
      runPack: (pack, subContext, extra) => runAgent(deps, subContext, pack, { ...(extra.plan ? { plan: extra.plan } : {}), ...(extra.design ? { design: extra.design } : {}) }),
      // The designer agents (RFC 0013): the card's design reference and its budget, read at call time (the budget is bound late).
      design: {
        context: async (task) => {
          const policy = await policies.for(task.repoPath);
          const settings = designSettings(policy.design);
          return { off: settings.off, cardOff: designDecisions?.cardOff ? await designDecisions.cardOff(task.id) : false, ref: designRefOf({ text: `${task.title}\n${task.description}`, attachments: cardOf(task).attachments, settings }) };
        },
        get budget() {
          return designDecisions?.budget;
        },
      },
      get decide() {
        return planDecisions?.decide ?? null;
      },
      // size_estimate, read at call time as `decide` is: main.ts binds it late.
      size: {
        get decide() {
          return planDecisions?.size?.decide ?? null;
        },
        get similar() {
          return planDecisions?.size?.similar;
        },
      },
      // The split exit, read at call time like the decisions: the decomposer, split_check and the card's depth are bound late.
      split: {
        get decompose() {
          return planDecisions?.split?.decompose ?? null;
        },
        get check() {
          return planDecisions?.split?.check ?? null;
        },
        depthOf: (task) => (planDecisions?.split?.depthOf ? planDecisions.split.depthOf(task) : Promise.resolve(1)),
        via: (task) => (planDecisions?.split?.via ? planDecisions.split.via(task) : Promise.resolve("cards")),
      },
      policies: { for: (repoPath) => policies.for(repoPath) },
      ...(graphs ? { graph: graphs.graph, graphReady } : {}),
    }),
    // Setup reads the repo checkout itself (no worktree yet) and proves what it proposes in the image.
    setup: setupRunner({ runPack: (context) => runAgent(deps, context, "setup", { checkout: true }), exec: checksExec, rig: proofRig, machinePolicy: config.sandboxPolicy, stateDir: config.stateDir }),
    // ci_watch polls the PR's checks on the host and only calls its pack when one is red.
    ci_watch: ciWatchRunner({
      github,
      ...githubWatch,
      runPack: (context, ci) => runAgent(deps, context, "ci_watch", { ci }),
      // A conflict the rebase cannot settle goes to the same merge round Deliver uses (declared below, called later).
      resolveConflicts: (context, input) => resolveConflicts!(context, input),
      // A finding's `reproduce` is checked against the repository's own commands, read from the user's checkout (never the card's folder).
      reproduceCommands: async (repoPath) => readRepoCommands(repoPath, ((await policies.for(repoPath)).checks ?? []).map((c) => c.run)),
      // What kind of red it is is a typed decision (ci_failure_class), bound late like the other decisions; the investigator is asked for the fix only for a real failure.
      get decide() {
        return verifyDecisions?.decide ?? null;
      },
      // What the class's later facts are written onto, and the last real red the card's CI stage judged (for a green after a Build fix).
      truth: truth ?? undefined,
      lastRed: async (taskId) => (verifyDecisions?.lastRed ? verifyDecisions.lastRed(taskId) : null),
      policy: async (repoPath) => {
        const { factory, decisions } = await policies.for(repoPath);
        return { reruns: factory.verify.ci_flaky_reruns, autoRebase: factory.verify.auto_rebase, decisions };
      },
    }),
    // e2e skips repos with no web surface; without the QA image it passes with a note.
    e2e: qaImage
      ? e2eRunner({
          runPack: (context, extra, pack) => runAgent(deps, context, pack ?? "e2e", extra ?? {}),
          // The accessibility audit after the browser run (RFC 0013): the repo's design settings, a person's "design off" for the card, and the design budget (late-bound).
          design: {
            settings: async (repoPath, taskId) => {
              const s = designSettings((await policies.for(repoPath)).design);
              return { off: s.off, cardOff: designDecisions?.cardOff ? await designDecisions.cardOff(taskId) : false, level: s.a11y.level, mode: s.a11y.mode };
            },
            get budget() {
              return designDecisions?.budget;
            },
            waived: async (taskId) => (designDecisions?.waived ? designDecisions.waived(taskId) : []),
          },
          // The design parity review after the audit (RFC 0013, phase 3): a read-only sub-run over the captures, then the frame | build pairs on the host.
          designParity: (context, parity, unplaced) =>
            runDesignParity(
              {
                run: (subContext, extra) => runAgent(deps, subContext, "design_parity", extra),
                spec: (c) => designSpecOf(c.approvals),
                bar: async (repoPath) => parityBarOf((await policies.for(repoPath)).design),
                pair: pairImages,
                get budget() {
                  return designDecisions?.budget;
                },
                waived: async (taskId) => (designDecisions?.waived ? designDecisions.waived(taskId) : []),
                stateDir: config.stateDir,
              },
              context,
              parity,
              unplaced,
            ),
          openApp: (input) => openApp(appDeps, input),
          openPreview: (input) => openPreview(appDeps, input),
          policy: (repoPath) => policies.for(repoPath),
          get decide() {
            return verifyDecisions?.decide ?? null;
          },
          overrides: (repoPath) => policies.for(repoPath).then((p) => p.decisions),
          truth: truth ?? null,
          stateDir: config.stateDir,
        })
      : missingQaImageRunner(),
    // Evidence runs on the host from what e2e left in the state dir: it picks a format (a decision), assembles the pack and keeps its media.
    evidence: evidenceStage({
      stateDir: config.stateDir,
      latestE2e,
      latestFinish: evidenceDeps.latestFinish,
      ...(evidenceDeps.reports ? { reports: evidenceDeps.reports } : {}),
      save: evidenceDeps.save,
      truth: truth ?? null,
      get decideFormat() {
        return evidenceDeps.decisions.decide;
      },
      policies: { for: (repoPath) => policies.for(repoPath) },
      headCommit,
      videoImage: async () => videoImage,
      publishing: { github, publish: publishByPolicy, slugOf: originSlugOf },
      repoPrivate: repoPrivateOf(github, originSlugOf),
      // Host git on a workspace goes through `at()` inside diffNameStatus; a failure means "unknown", which makes the film stale.
      changedBetween: async (worktreePath, from, to) => {
        try {
          return (await diffNameStatus(worktreePath, from, to)).split("\n").flatMap((line) => line.split("\t").slice(1).filter((p) => p !== ""));
        } catch {
          return null;
        }
      },
      privacy: async (texts, repoPath, taskId) => judgePrivacy(verifyDecisions?.decide ?? null, (await policies.for(repoPath)).decisions, texts, repoPath, { truth, taskId }),
      ...(videoImage ? { scanImages: (dir: string, signal: AbortSignal) => scanImages({ sandbox: runSandbox, image: config.runnerVideoImage, limitsOf: async () => sandboxSizeOf(await policies.for(null), "untrusted") }, { id: dir.split("/").pop() ?? "shots", dir, signal }) } : {}),
      video: videoImage
        ? videoPipeline({
            sandbox: runSandbox,
            image: config.runnerVideoImage,
            stateDir: config.stateDir,
            runPack: (pack, subContext, extra) => runAgent(deps, subContext, pack, extra),
            config: async (repoPath) => (await policies.for(repoPath)).factory.evidence,
            decide: () => verifyDecisions?.decide ?? null,
            truth: truth ?? null,
            overrides: async (repoPath) => (await policies.for(repoPath)).decisions,
            limitsOf: async (repoPath, trust) => sandboxSizeOf(await policies.for(repoPath), trust),
          })
        : null,
    }),
    // The PR tasks' own stages: the host fetches the diff or the threads, the pack answers.
    reviewing: prReviewRunner({
      github,
      localDiff: ({ repoPath, baseRef, worktree }) => localPrDiff(repoPath, baseRef, worktree),
      syncHead: syncPrHead,
      headOf: headCommit,
      compliance,
      // The security, migration, infrastructure and second-opinion passes: sub-runs of their own packs, all at once beside the main review. Each reads a read-only clone of its own, cloned from the card's repository at the PR's head (what the main reviewer reads), so the card's folder is never touched; finding_confirm is bound late like Verify's decisions.
      helpers: {
        workspace: {
          make: async (subContext, label) => {
            const repoPath = subContext.task.repoPath;
            const cardPath = subContext.task.worktreePath;
            if (!repoPath || !cardPath) throw new Error("the task has no PR workspace to review");
            const path = join(config.worktreesDir, basename(repoPath), `${subContext.runId}.review`);
            const branch = `luna-review/${label}`;
            removeClone(path);
            inUseClones.add(path);
            try {
              await reviewClone(cardPath, path, branch);
            } catch (error) {
              inUseClones.delete(path);
              removeClone(path);
              throw error;
            }
            return { path, branch };
          },
          remove: (workspace) => {
            removeClone(workspace.path);
            inUseClones.delete(workspace.path);
          },
        },
        run: (subContext, pack, review, workspace, mounts) => runAgent(deps, subContext, pack, { review, ...(workspace ? { workspace } : {}), ...(mounts?.length ? { mounts: [...mounts] } : {}) }),
        get decide() {
          return verifyDecisions?.decide ?? null;
        },
        decisions: async (repoPath) => (repoPath ? (await policies.for(repoPath)).decisions : {}),
        // The risk read never suggests over luna.yaml, and asks the Codex login before it plans a second opinion on it.
        policy: async (repoPath) => {
          const policy = repoPath ? await policies.for(repoPath) : null;
          return { engines: policy?.engines ?? null, effort: policy?.effort ?? null };
        },
        engineReady: async (engine, repoPath) => (await deps.credentials.check(engine, { repo: repoPath })).available,
      },
      // A PR we reviewed before is reviewed again on the delta since, and our open threads are settled by thread_settle (bound late like finding_confirm).
      rereview: {
        git: { head: headCommit, diffSince: (worktree, since) => diffSince(worktree, since), fileAt: fileAtRev, ownCommits: (worktree, since, baseRef, repoPath) => ownCommitsSince(repoPath, baseRef, worktree, since) },
        readNow: (worktree, path, line) => excerptOf(worktree, { path, line, severity: "nit", title: "", body: "", confidence: 1 }),
        get decide() {
          return verifyDecisions?.decide ?? null;
        },
        get intent() {
          return shipDecisions.decide;
        },
        decisions: async (repoPath) => (repoPath ? (await policies.for(repoPath)).decisions : {}),
        ...(truth ? { truth, stateDir: config.stateDir } : {}),
      },
      runPack: (context, review, workspace) => runAgent(deps, context, "reviewing", { review, ...(workspace ? { workspace } : {}) }),
      // A big PR's diff as files in a folder of the machine's, mounted read-only for the passes and the compliance lead.
      limits: async (repoPath) => {
        const review = (await policies.for(repoPath)).factory.review;
        return { shardLines: review.shard_lines, maxShards: review.max_shards };
      },
      diffFiles: { write: (runId, files, whole) => writeDiffFiles(config.stateDir, runId, files, whole), remove: removeDiffFiles },
      ...(reviewLinks ? { links: reviewLinks } : {}),
      ...(jira
        ? {
            jiraFor: jira,
            // The repo's own luna.yaml names its Jira project; a PR's keys of other projects are not read.
            projects: async (repoPath: string | null) => {
              const project = repoPath ? (await policies.for(repoPath)).jira?.project : null;
              return project ? [project] : [];
            },
          }
        : {}),
    }),
    // `t` on a PR: the same answering round as the ship watch (`answerOwed`), on the review loop the watch uses.
    addressing: prAddressRunner({ github, loop: reviewLoop, policies, evidence: { load: async () => null } }),
    // The watch: the PR is made ready with the pack on it, then watched until a merge is due or a person is needed.
    awaiting_ship: shipWatchRunner({
        exec,
        github,
        ...(stack ? { stack: { facts: stack.facts, defaultBranch: stack.defaultBranch } } : {}),
        // Ship publishes the task's Evidence Pack once it is complete and its commit is the PR head.
        evidence: { load: evidenceDeps.load, save: saveEvidence, publish: publishByPolicy, store: evidenceStore },
        // Then the PR is watched until it merges: by policy the machine merges it, else a person does.
        stateDir: config.stateDir,
        monitor: shipMonitor({
          github,
          ...githubWatch,
          ...(stack ? { stack: { facts: stack.facts, defaultBranch: stack.defaultBranch, clearBase: stack.clearBase, ...(stack.hasChildren ? { hasChildren: stack.hasChildren } : {}) } } : {}),
          // A merged card's repository gets its graph rebuilt at once (D8).
          ...(graphs?.rebuild ? { onMerged: graphs.rebuild } : {}),
          truth: truth ?? null,
          policies,
          latestFinish: evidenceDeps.latestFinish,
          // A changed test file points to its scenario: the Build Report's tagged tests.
          buildTests: async (taskId) => ((await evidenceDeps.reports?.(taskId).catch(() => null))?.build?.tests ?? []).map((t) => ({ scenario: t.scenario, file: t.file ?? null })),
          evidence: { load: evidenceDeps.load, save: saveEvidence, publish: publishByPolicy, store: evidenceStore },
          loop: reviewLoop,
          stateDir: config.stateDir,
          // Read at each look: settings/machine may change it.
          get pollMs() {
            return config.shipPoll.intervalMs;
          },
        }),
    }),
    // The merge (decided again on GitHub's facts at that moment).
    shipping: mergeRunner({ github, ...(stack ? { stack: { facts: stack.facts, defaultBranch: stack.defaultBranch, ...(stack.hasChildren ? { hasChildren: stack.hasChildren } : {}) } } : {}), policies, evidence: { load: evidenceDeps.load }, truth: truth ?? null, stateDir: config.stateDir, ...(graphs?.rebuild ? { onMerged: graphs.rebuild } : {}), get pollMs() {
        return config.shipPoll.intervalMs ?? FACTORY_DEFAULTS.ship.poll_minutes * 60_000;
      } }),
    // The retro, after the merge: its proposal waits at the same state for a person, and a card with nothing to learn closes by itself.
    reviewing_memory: memoryReviewRunner({
      runPack: async (context, ship, factCandidates) => runAgent(deps, context, "reviewing_memory", { history: (await history?.(context.task.id)) ?? null, ...(ship ? { ship } : {}), ...(factCandidates?.length ? { factCandidates } : {}) }),
      // The learned facts that earned a place in the project context: the retro names them, a person approves.
      candidates: async (context) => (context.task.repoPath && economy ? economy.promotable(context.task.repoPath, (await policies.for(context.task.repoPath)).factory.economy) : []),
      stateDir: config.stateDir,
      ...(retroFacts ? { facts: retroFacts } : {}),
      // worth_learning binds late, with the other ship decisions.
      get decide() {
        return shipDecisions.decide;
      },
      overrides: async (repoPath) => (await policies.for(repoPath)).decisions.worth_learning,
    }),
  };
  const resolveConflicts: DeliverDeps["resolveConflicts"] = (context, input) =>
    mergeRound({ github, loop: reviewLoop, policies, evidence: { load: evidenceDeps.load, save: saveEvidence, publish: publishByPolicy, store: evidenceStore }, stateDir: config.stateDir }, context, input);
  // The end of Build: a branch that conflicts with its base is merged now, so Verify proves the merged tree (`withBaseMerge`). The default branch is GitHub's answer for the slug.
  if (real.implementing) {
    real.implementing = withBaseMerge(real.implementing, {
      probe: async (context) => {
        const { worktreePath, repoPath } = context.task;
        const slug = worktreePath ? await originSlugOf(worktreePath) : null;
        if (!worktreePath || !slug) return null;
        return probeBaseConflict(exec, worktreePath, repoPath ?? worktreePath, () => github.defaultBranch(slug).catch(() => null));
      },
      mergeRound: (context, input) => resolveConflicts!(context, { ...input, slug: input.slug }),
    });
  }
  return { stubReason: null, compliance, docsDrift, real, resolveConflicts, verifyPack, reproduceChecks: reproduceFor, checksExec, proofRig, shipGateProbe: shipGateProbe({ github, ...(stack ? { stack: { facts: stack.facts, defaultBranch: stack.defaultBranch } } : {}), policies, evidence: { load: evidenceDeps.load }, stateDir: config.stateDir }), agentDeps: { ...(egress ? { egress } : {}), image: config.runnerImage, approvals, repoImages, imageSource, imageEvents, repoImageOf: async (repoPath: string, signal?: AbortSignal) => (await repoImages.ensure(repoPath, signal)).image, credentials, stateDir: config.stateDir, worktreesDir: config.worktreesDir, policies } };
}

/** Packs on demand (`POST /runs`): on whenever agents are, off (undefined, the route's 503) only
 *  with MACHINE_AGENTS=off. Not tied to the stages' Claude credential: each call needs only its
 *  own engine's, which PackRuns checks per call (409 `no_credential` when it is missing), so a
 *  machine with only a Codex login still runs a `codex:*` pack. */
export function buildPackRuns(
  config: Pick<Config, "agents" | "runnerImage" | "stateDir">,
  deps: Omit<PackRunsDeps, "image" | "stateDir" | "credentials"> & { credentials?: Credentials },
): PackRuns | undefined {
  if (!config.agents) return undefined;
  return new PackRuns({ ...deps, image: config.runnerImage, stateDir: config.stateDir, credentials: deps.credentials ?? machineCredentials() });
}

export interface RunnerForDeps {
  real: Partial<Record<TaskState, StageRunner>>;
  realDeliverRunner: StageRunner;
  realVerifyRunner: StageRunner;
  shipRunner: StageRunner;
  stubRunnerFor: (stage: TaskState) => StageRunner;
  /** The PR routes' take on the shared stages; absent (tests) means every route runs the feature runners. */
  pr?: {
    /** `verifying` on ci_fix and address: the project's checks, never the review pack. */
    checksOnlyVerifyRunner: StageRunner;
    /** `shipping` on review: post the verdict the gate carried. */
    postVerdictRunner: StageRunner;
  };
}

/** Delivering and verifying always run for real; shipping falls back to the stub ship
 *  runner only when the memory-review wrapper wasn't built (agents off). Everything else
 *  is whatever `buildRealStages` built, or a stub. A stage the routes share picks its
 *  runner from the task's route at run time. */
export function buildRunnerFor(deps: RunnerForDeps): (stage: TaskState) => StageRunner {
  const byRoute =
    (feature: StageRunner, pr: Partial<Record<TaskRoute, StageRunner>>): StageRunner =>
    (context) =>
      (pr[context.task.route] ?? feature)(context);
  return (stage) => {
    const pr = deps.pr;
    if (stage === "delivering") return deps.realDeliverRunner;
    if (stage === "verifying") {
      return pr ? byRoute(deps.realVerifyRunner, { ci_fix: pr.checksOnlyVerifyRunner, address: pr.checksOnlyVerifyRunner }) : deps.realVerifyRunner;
    }
    if (stage === "shipping") {
      const feature = deps.real.shipping ?? deps.shipRunner;
      return pr ? byRoute(feature, { review: pr.postVerdictRunner }) : feature;
    }
    return deps.real[stage] ?? deps.stubRunnerFor(stage);
  };
}
