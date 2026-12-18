// Wires up which StageRunner serves which TaskState: the real agent packs (when a
// credential and the runner image are available), the host-only runners that always run
// for real, and the stub fallback.
import { FACTORY_DEFAULTS, PACKS, credentialOwner, designSettings, parityBarOf } from "@hardness/contracts";
import { checkEnv } from "@hardness/domain/verify";
import { cardOf } from "@hardness/domain/shared";
import { designRefOf } from "@hardness/domain/e2e";
import type { EvidencePack, QuestionsContext, ShipContext, TaskRoute, TaskState } from "@hardness/contracts";

import type { CheckSpec, CoverageSummary, CredentialOwner, Ledger, RunSummary } from "@hardness/contracts";

import type { Config } from "../config.ts";
import { machineCredentials, removeStaleCodexTemps } from "@hardness/adapters/credentials";
import type { Credentials } from "@hardness/application/shared";
import { HOST_GIT } from "@hardness/domain/shared";
import { EvidenceStore } from "@hardness/application/evidence";
import { publishChosen } from "@hardness/application/evidence";
import type { Graph } from "@hardness/application/graph";
import type { TruthSink } from "@hardness/application/agents";
import type { Decide } from "@hardness/application/verify";
import { mcpFactory } from "./mcp.ts";
import { Container } from "../container.ts";
import { EVIDENCE_STORAGE, FREEZE, FS, GIT, PROCESS, SANDBOX, type SandboxResult, type SandboxRun } from "@hardness/application/shared";
import { type AgentDeps, type AgentExtra, agentRunners, runAgent } from "@hardness/application/build";
import { ciWatchRunner } from "@hardness/application/verify";
import { detectWeb, e2eRunner, missingQaImageRunner } from "@hardness/application/e2e";
import { runDesignParity } from "@hardness/application/e2e";
import { pairImages } from "@hardness/adapters/image";
import { designSpecOf } from "@hardness/domain/pipeline";
import { type EvidenceDeps, type EvidenceStageDeps, evidenceStage } from "@hardness/application/evidence";
import { type RetroFacts, memoryReviewRunner } from "@hardness/application/pipeline";
import type { StageContext, StageResult, StageRunner } from "@hardness/application/shared";
import { type PlanDeps, planStage } from "@hardness/application/planning";
import { type TriageSignalDeps, withTriageSignals } from "@hardness/application/planning";
import { prAddressRunner } from "@hardness/application/review";
import type { Jira } from "@hardness/application/jira";
import { type PrReviewDeps, prReviewRunner, reviewRadiusOf } from "@hardness/application/review";
import { videoPipeline } from "@hardness/application/evidence";
import { scanImages } from "@hardness/application/evidence";
import { judgePrivacy } from "@hardness/application/evidence";
import { setupRunner } from "@hardness/application/pipeline";
import { mergeRunner } from "@hardness/application/ship";
import { shipWatchRunner } from "@hardness/application/ship";
import { type CheckProgress, type ReviewLoop, type ShipDecide } from "@hardness/application/ship";
import { withBaseMerge } from "@hardness/application/ship";
import { mergeRound } from "@hardness/application/ship";
import type { DeliverDeps } from "@hardness/application/ship";
import { type ShipMonitorDeps, shipMonitor } from "@hardness/application/ship";
import { threadSettled } from "@hardness/application/review";
import { excerptOf, verifyRunner } from "@hardness/application/verify";
import { loadCredential } from "@hardness/adapters/credentials";
import { type ApprovedBases, approvedBases } from "@hardness/adapters/fs";
import { dockerImages } from "@hardness/adapters/docker";
import { repoSlug } from "@hardness/adapters/graph";
import { ensureGraphReady } from "@hardness/application/graph";
import { type RepoImageEvent, repoImages as makeRepoImages } from "@hardness/application/sandbox";
import { type RepoImageSource, repoImageSource } from "@hardness/application/sandbox";
import { homedir } from "node:os";
import { machineProjectSecrets } from "@hardness/adapters/credentials";
import { PACKAGE_MANAGER_CONFIG, configFilesChanged } from "@hardness/application/sandbox";
import { InstallFailedError, type InstallInput, type InstallOutcome, ensureInstalled } from "@hardness/application/sandbox";
import { checkGit, dropHelperRefs, helperWorkspace, isAncestor, landPicked, pickOnto, settleLanding, takeHelperCommits } from "@hardness/adapters/git";
import { pickEngine } from "@hardness/application/agents";
import { type Grouping, withWriters, writerRoom } from "@hardness/application/build";
import { groupsOf, independent, remaining } from "@hardness/domain/planning";
import { removeNestedRepositories } from "@hardness/adapters/git";
import { removeDiffFiles, writeDiffFiles } from "@hardness/application/review";
import { ensureClone, inUseClones, isClone, localPrDiff, ownCommitsSince, removeClone, reviewClone, syncPrHead } from "@hardness/adapters/git";
import { type ProofRig, proofAppDeps } from "@hardness/application/projects";
import type { DesignBudget } from "@hardness/domain/e2e";
import type { Waiver } from "@hardness/domain/e2e";
import { sandboxSizeOf } from "@hardness/domain/shared";
import { type Trust, trustOf } from "@hardness/domain/shared";
import { runtimeChecker } from "@hardness/adapters/docker";
import { seccompChecker } from "@hardness/adapters/docker";
import { randomUUID } from "node:crypto";
import { resizeContainer } from "@hardness/adapters/docker";
import { holdingSlot } from "@hardness/application/build";
import { runSlots } from "@hardness/application/build";
import { execInSandbox, guardImageProblem as guardImageProblemOf, imageExists, imageId, imageLabel, readHostCapacity, hostCapacity, removeLeftoverContainers, removeVerifyCacheVolumes, runSandbox, sandboxExecutor, setHostCapacity, setSecretsRoot } from "@hardness/adapters/docker";
import { setCardCacheRemover } from "@hardness/application/pipeline";
import { removeLeftoverApps } from "@hardness/adapters/docker";
import { openCardNetwork, openPlainNetwork, removeLeftoverNetworks } from "@hardness/adapters/docker";
import { startServices } from "@hardness/adapters/docker";
import { type AppDeps, openApp, openPreview } from "@hardness/application/e2e";
import { type EgressPolicy, blockedPayloads } from "@hardness/application/sandbox";
import { buildEgress } from "./egress.ts";
import { PackRuns, type PackRunsDeps } from "@hardness/application/agents";
import { PolicyStore } from "@hardness/application/projects";
import { keepFolder } from "@hardness/application/sandbox";
import { hostBaselineWorkspace, hostFreshWorkspace, publishBranch } from "@hardness/adapters/git";
import { at } from "@hardness/adapters/git";
import { repoPrivateOf } from "@hardness/application/e2e";
import { commitFiles, rebaseOntoDefault } from "@hardness/adapters/git";
import { probeBaseConflict, changedPaths, changedSince, diffSince, fileAtRev, diffNameStatus, originSlugOf, dirtyFiles, gitIdentity, blobsAtRepo, branchBase, sweepBaseOf, commitAll, currentBranch, headCommit, lockfilesAt, nestedLockfilesAt, restoreFiles, readCommitDiff, rebasedCopy, resetWorktree, stagePending } from "@hardness/adapters/git";
import { checkpointPush } from "@hardness/application/pipeline";
import { judgeRedCheck } from "@hardness/application/build";
import { type SweepOutcome, runChecks, runSweep, sweepMemoriesOf } from "@hardness/application/verify";
import { confirmOnBase, rebaseWhenBaseRed } from "@hardness/application/verify";
import { baseAnswerStore } from "@hardness/adapters/fs";
import { ensurePrepared, withPrepare } from "@hardness/application/sandbox";
import { noIdentityDetail } from "@hardness/application/verify";
import { rmSync } from "node:fs";
import { appendFile, mkdir, rm } from "node:fs/promises";
import { basename, join, resolve, sep } from "node:path";
import { readRegularFile } from "@hardness/adapters/fs";
import { testExcerpt } from "@hardness/domain/planning";
import { readRepoCommands } from "@hardness/application/verify";
import { reproduceChecksOf, withReproduce } from "@hardness/application/verify";
import { buildTestsStep, runTaggedChecks } from "@hardness/application/build";
import { exec } from "@hardness/adapters/process";
import { type GitHub, noTokenGitHub } from "@hardness/application/shared";
import { type ComplianceDeps } from "@hardness/application/review";
import { type DocsDriftDeps } from "@hardness/application/verify";
import { sharedWiki } from "@hardness/adapters/git";
import { type ShipGateProbe, shipGateProbe } from "@hardness/application/ship";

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
  verifyPack: ((context: StageContext, extra?: { blastRadius?: string[]; coverage?: CoverageSummary; image?: string; detectedChecks?: CheckSpec[] }) => Promise<StageResult>) | null;
  /** The card's CI-reproduce checks (`reproduceChecksOf`), which `main.ts` adds to Verify's list for each run; none when stages are stubs. */
  reproduceChecks: (context: StageContext) => Promise<CheckSpec[]>;
  /** Runs a project's checks inside the runner image; null when stages are stubs. */
  checksExec: ReturnType<typeof sandboxExecutor> | null;
  /** Where a luna.yaml is proven: a throwaway clone and the browser run's app start; null when stages are stubs. */
  proofRig: ProofRig | null;
  /** What any pack run outside the pipeline needs (Jira intake): the image,
   *  the credentials, the state dir, the worktrees dir and each repo's luna.yaml; null when agents are off or something is missing. */
  agentDeps: { egress?: EgressPolicy; image: string; approvals: ApprovedBases; repoImages: ReturnType<typeof makeRepoImages>; imageSource: RepoImageSource; imageEvents: ImageEventSink; repoImageOf: (repoPath: string, signal?: AbortSignal) => Promise<string>; credentials: Credentials; sandbox: (run: SandboxRun) => Promise<SandboxResult>; stateDir: string; worktreesDir: string; policies: PolicyStore } | null;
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

/** Why an image is not the stage guard (it has no dev.hardness.guard label: wrong name, or never built), or null. */
export const guardImageProblem = (image: string, label: (image: string, name: string) => Promise<string | null> = imageLabel): Promise<string | null> => guardImageProblemOf(image, label);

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
  latestE2e: EvidenceDeps["latestE2e"],
  policies: PolicyStore = new PolicyStore(),
  history?: TaskHistory,
  github: GitHub = noTokenGitHub(),
  /** Each engine's credential, gated by what the machine holds back; defaults to the credentials alone. */
  engineCredentials: Credentials = machineCredentials(),
  /** Triage's first read of a ticket with no signals; `classify` is bound late, once PackRuns exists. */
  triageSignals?: TriageSignalDeps,
  /** The plan stage's decisions (coverage, plan check, risk): `decide` is bound late, once PackRuns exists; null runs the stage without them. */
  planDecisions?: { decide: PlanDeps["decide"]; size?: { decide: NonNullable<PlanDeps["size"]>["decide"]; similar?: NonNullable<PlanDeps["size"]>["similar"] }; split?: { decompose: NonNullable<PlanDeps["split"]>["decompose"]; check: NonNullable<PlanDeps["split"]>["check"]; depthOf?: NonNullable<PlanDeps["split"]>["depthOf"]; via?: NonNullable<PlanDeps["split"]>["via"] }; repos?: PlanDeps["repos"] },
  /** The machine's code graphs, mounted read-only in every stage; `ensure` asks for a first build of a repo with none. */
  graphs?: { graph: Graph; ensure: (repoPath: string) => void; rebuild?: (repoPath: string) => void },
  /** Build's checks (red_check, scope_check): `decide` is bound late, once PackRuns exists; null runs Build without them. */
  buildDecisions?: { decide: Decide | null; /** Build's budget now, read between a failed sweep's fix runs: bound once the pipeline exists. */ budget?: (taskId: string) => Promise<{ spent: boolean; minutesLeft: number }>; latched?: () => CredentialOwner[] },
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
  stack?: { baseFor: NonNullable<AgentDeps["baseFor"]>; clearBase: NonNullable<AgentDeps["clearBase"]>; restacked?: NonNullable<ShipMonitorDeps["stack"]>["restacked"]; /** The checklist's and the merge rule's view of the parent. */ facts: NonNullable<ShipMonitorDeps["stack"]>["facts"]; defaultBranch: NonNullable<ShipMonitorDeps["stack"]>["defaultBranch"]; /** Whether another open card is stacked on a card (its branch is kept). */ hasChildren?: (id: string) => Promise<boolean> },
  /** The token economy: what each run starts with; absent, a run gets none. */
  economy?: AgentDeps["economy"],
  /** The Jira site of a repository (the review route reads the tickets a PR names); null or absent gives the reviewer none. */
  jira?: ((repoPath: string | null) => Promise<{ site: string; jira: Jira } | null>) | null,
  /** What the review route links a PR to (the board's cards, the Jev fallback, where the links are kept); absent, only the keys a PR names are read. */
  reviewLinks?: PrReviewDeps["links"],
  /** The designer agents' budget and a card's "design off" (RFC 0013), bound once the pipeline exists; absent, no budget applies and design stays on. */
  designDecisions?: DesignDecisions,
  /** What ends a pass of the ship watch and of the CI watch. */
  githubWatch?: Pick<ShipMonitorDeps, "fence" | "trustedBots">,
  /** The stage guards' judge: bound late by the machine, once its listener is up. Absent, no guard has a judge. */
  guardJudge?: AgentDeps["guardJudge"],
  /** The retro's counting data (ledger and changed files); absent, the retro stores no counts. */
  retroGround?: (taskId: string) => Promise<{ slices: Array<{ estLoc?: number | null | undefined; actualLoc?: number | null | undefined }>; changed: string[] }>,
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
  // A guard the policy asks for needs its image. The machine says so at start, and again as env_broken on the first guarded stage, which never runs unguarded.
  const guardAsked = config.egress.relay && (config.sandboxPolicy.guard.trusted !== "off" || config.sandboxPolicy.guard.untrusted !== "off");
  const noGuard = guardAsked ? await guardImageProblem(config.runnerGuardImage) : null;
  if (noGuard) console.warn(`${noGuard}: every Claude stage with tools will escalate as env_broken until it is built, or set guard.trusted and guard.untrusted to off`);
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
  // luna.yaml's base, else the devcontainer's image, both read from the default branch of the user's checkout; its `containerEnv` reaches the repo's own commands only.
  const imageSource = repoImageSource({ fs: Container.get(FS), git: Container.get(GIT), policies, machinePolicy: config.sandboxPolicy });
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
    ensureInstalled({ stateDir: config.stateDir, sandbox: Container.get(SANDBOX), policies, containerEnvOf, repoImages, imageId, lockfilesAt, nestedLockfilesAt, exec: execInSandbox, ...(egress ? { egress } : {}), removeNested: removeNestedRepositories, dirtyFiles, restoreFiles, configChanged: (i) => configFilesChanged({ cardBlobs: (w, c, names) => lockfilesAt(w, c, names), userBlobs: (r, c, names) => blobsAtRepo(r, c, names), baseOf: (w, r) => branchBase(w, r) }, i) }, input);
  // After a successful install, the repository's own `sandbox.prepare` commands run once in the same clone (packages/application/src/sandbox/prepare.ts); none set, nothing runs.
  const install = withPrepare(installOnly, (input) => ensurePrepared({ stateDir: config.stateDir, sandbox: Container.get(SANDBOX), policies, containerEnvOf, repoImages, exec: execInSandbox, ...(egress ? { egress } : {}), removeNested: removeNestedRepositories, dirtyFiles, restoreFiles }, input));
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
    sandbox: Container.get(SANDBOX),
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
      return { path, head: await headCommit(path).catch(() => undefined), close: async () => removeClone(path) };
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
  // The reviewers read the same blast radius Verify's reviewer reads.
  const radiusOf = graphs ? reviewRadiusOf(graphs.graph) : async () => [];
  const graphReady = graphs ? (input: Parameters<typeof ensureGraphReady>[1]) => ensureGraphReady({ graph: graphs.graph, policies }, input) : undefined;
  const deps = {
    image: config.runnerImage,
    // SafeAgents' guard runs only with the relay on, because it forwards to the relay. A run asks for it from the policy, and `runSandbox` checks the image.
    ...(config.egress.relay ? { guardImage: config.runnerGuardImage } : {}),
    // The judge goes to the runner with or without the relay: the factory's own gate asks it through files. Its listener (SafeAgents) is up only with the relay.
    ...(guardJudge ? { guardJudge } : {}),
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
    sandbox: (run: SandboxRun) => Container.get(SANDBOX).runSandbox(run),
    git: Container.get(GIT),
    fs: Container.get(FS),
    process: Container.get(PROCESS),
    sandboxPort: Container.get(SANDBOX),
    worktreesDir: config.worktreesDir,
    stateDir: config.stateDir,
    // The MCP servers a pack may bridge (RFC 0013): one client per stage run.
    mcpFor: mcpFactory(config).mcpFor,
    mcpUntrusted: config.mcp.untrusted,
    // The implementer's ui-designer helper reads the design budget, a card's "design off" and the earlier picks at call time (bound late in main.ts).
    design: designDecisions,
    // The helper's pick needs git 2.40: the check runs once, the first time a run asks.
    gitProblem: (() => { let problem: Promise<string | null> | undefined; return () => (problem ??= checkGit()); })(),
    exec: checksExec,
    hostExec: exec,
    // Bound once the pipeline exists, as the budget is: before that no window is held.
    latched: () => buildDecisions?.latched?.() ?? [],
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
  const verifyPack = (context: StageContext, extra?: { blastRadius?: string[]; coverage?: CoverageSummary; image?: string; detectedChecks?: CheckSpec[] }) =>
    runAgent(deps, context, "verifying", { ...(extra?.blastRadius?.length ? { blastRadius: extra.blastRadius } : {}), ...(extra?.coverage ? { coverage: extra.coverage } : {}), ...(extra?.image ? { image: extra.image } : {}), ...(extra?.detectedChecks?.length ? { detectedChecks: extra.detectedChecks } : {}) });
  const agents = agentRunners(deps);
  // Triage reads the ticket's repositories when its Jira board spans several, and names the ones the change belongs to.
  agents.triage = async (context: StageContext) => {
    const repos = planDecisions?.repos ? await planDecisions.repos.candidates(context.task).catch(() => []) : [];
    if (repos.length < 2) return runAgent(deps, context, "triage");
    const plan = { record: context.task.record ?? null, brief: "", criteria: context.task.criteria, assumptions: [], slices: [], repos: repos.map(({ slug, folders, kind }) => ({ slug, folders, ...(kind ? { kind } : {}) })) };
    return runAgent(deps, context, "triage", { plan });
  };
  const publishByPolicy = publishChosen(async (repoPath) => (await policies.for(repoPath)).factory.evidence.storage, { fs: Container.get(FS), evidenceStorage: Container.get(EVIDENCE_STORAGE) });
  const saveEvidence = (taskId: string, pack: EvidencePack) => evidenceDeps.save(taskId, { evidence: pack });
  const evidenceStore = new EvidenceStore(config.stateDir, Container.get(FS));
  /** The card's CI-reproduce checks (`reproduceChecksOf`): from the machine's stored ci_watch result, checked again against the repository's own commands, one `ci.reproduce_dropped` event for each that no longer validates. */
  const reproduceFor = (context: StageContext) =>
    reproduceChecksOf(
      { latest: (taskId) => evidenceDeps.latestFinish(taskId, "ci_watch"), commands: async (repoPath) => readRepoCommands(Container.get(FS), repoPath, ((await policies.for(repoPath)).checks ?? []).map((c) => c.run)) },
      context.task,
      async (kind, payload) => void (await context.emit?.(kind, payload).catch(() => {})),
    );
  /** The project's checks over what changed since `since` (a commit the machine read): luna.yaml's list, no review pack. */
  const deltaChecks = (context: StageContext, since: string, base?: string, progress?: CheckProgress) =>
    verifyRunner({
      git: Container.get(GIT),
      fs: Container.get(FS),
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
      ...(progress ? { progress } : {}),
    })(context);
  /** The review loop: the decisions bind late; the sub-runs are the same packs the stages run, on the task's own worktree. The ship watch and the delivering stage's conflict resolution share it. */
  const reviewLoop: ReviewLoop = {
    get decide() {
      return shipDecisions.decide;
    },
    runPack: (pack, subContext, extra) => {
      if (pack === "pr_reply") return runAgent(deps, subContext, "pr_reply", { ship: extra as ShipContext });
      const more = extra as { threads?: AgentExtra["threads"]; baseCommit?: string; fixDelta?: AgentExtra["fixDelta"]; ci?: AgentExtra["ci"]; install?: false };
      return runAgent(deps, subContext, pack, { ...(more.threads ? { threads: more.threads } : {}), ...(more.baseCommit ? { baseCommit: more.baseCommit } : {}), ...(more.fixDelta ? { fixDelta: more.fixDelta } : {}), ...(more.ci ? { ci: more.ci } : {}), ...(more.install === false ? { install: false as const } : {}) });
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
        await checkpointPush({ git: Container.get(GIT), exec, branch, cwd: worktreePath, follows: "green", signal: context.signal, tip: () => headCommit(worktreePath), ...(context.emit ? { emit: context.emit } : {}), ...(context.note ? { note: context.note } : {}) });
      },
    });
  // What each card's sweeps found, by commit and check set: a round that ends on a commit already swept is answered from it.
  const sweepMemories = sweepMemoriesOf();
  // The default-branch commits each card was already rebased onto because its base was red too: once per card and commit, so it never loops.
  const rebasedOnRedBase = new Set<string>();
  const real: Partial<Record<TaskState, StageRunner>> = {
    ...agents,
    // Build: a tests step (one failing, tagged test per scenario, committed by the machine) runs before the implementer.
    implementing: buildTestsStep({
      // The command a CI finding of this card reproduced with is one more check of its Build: it failed in CI and must pass (listed in Build's input, run by the sweep).
      implement: buildWithWriters(async (context, extra) => runAgent(deps, context, "implementing", { ...extra, ...(await reproduceFor(context).then((checks) => (checks.length > 0 ? { reproduceChecks: checks } : {}))) })),
      runWriter: (context, extra) => runAgent(deps, context, "build_tests", { ...(extra.plan ? { plan: extra.plan } : {}), ...(extra.noTestScenarios?.length ? { noTestScenarios: extra.noTestScenarios } : {}), ...(extra.machineChecks?.length ? { machineChecks: extra.machineChecks } : {}) }),
      judgeRed: async (check, repoPath, waive) => {
        const policy = repoPath ? await policies.for(repoPath) : null;
        return judgeRedCheck(buildDecisions?.decide ?? null, check, repoPath, policy?.decisions ?? {}, undefined, waive);
      },
      // The user's checkout is the source, never the card's folder: a card cannot turn its own scenario into a check.
      repoCommands: async (repoPath) => readRepoCommands(Container.get(FS), repoPath, ((await policies.for(repoPath)).checks ?? []).map((c) => c.run)),
      readTest: async (worktree, file, scenario) => {
        // The path is a tagged file git named in the diff: it stays inside the worktree, and a link or a big file is never read.
        const path = resolve(worktree, file);
        if (path !== worktree && !path.startsWith(`${worktree}${sep}`)) return null;
        return testExcerpt(await readRegularFile(path, 512 * 1024), scenario);
      },
      readSource: async (worktree, file) => {
        const path = resolve(worktree, file);
        if (path !== worktree && !path.startsWith(`${worktree}${sep}`)) return null;
        return readRegularFile(path, 512 * 1024);
      },
      // The tagged files run once through the repo's own test checks, narrowed to them, in the card's sandbox (a run slot each, as the sweep's commands).
      runTagged: async (context, worktree, files) => {
        const { task } = context;
        if (!task.repoPath) return null;
        const onBlocked = (_check: string, rows: Parameters<typeof blockedPayloads>[0]) => void Promise.all(blockedPayloads(rows, "check").map((payload) => context.emit?.("sandbox.egress_blocked", payload))).catch(() => {});
        return runTaggedChecks(
          {
            exec: checksExec,
            policy: async (repoPath) => { const policy = await policies.for(repoPath); return { checks: policy.checks, services: policy.services }; },
            // What the run leaves in the worktree (a coverage report, say) must not reach the tests step's diff.
            tree: {
              dirtyFiles,
              restoreFiles,
              head: headCommit,
              removeFiles: async (path, files) => {
                for (const file of files) {
                  const target = resolve(path, file);
                  if (target !== path && target.startsWith(`${path}${sep}`)) await rm(target, { recursive: true, force: true });
                }
              },
            },
          },
          { worktree, repoPath: task.repoPath, files, env: checkEnv(process.env), trust: trustOf(task), signal: context.signal, onBlocked },
        );
      },
      truth: truth ?? null,
      budget: async (context) => (buildDecisions?.budget ? buildDecisions.budget(context.task.id) : undefined),
      sweep: async function sweepCard(context: StageContext, rebaseAllowed = true): Promise<SweepOutcome> {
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
            base: branchBase,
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
          // What the base answered is kept on the machine's disk and shared with Verify's comparison (packages/adapters/src/fs/base-answer-store.ts).
          answers: {
            cache: baseAnswerStore(config.stateDir).forRepo(repoPath),
            image: (await repoImages.ensure(repoPath, undefined, task.id).catch(() => null))?.image ?? "",
            onAnswer: (answer) => void context.emit?.("build.base_answer", answer).catch(() => {}),
          },
          base: () => sweepBaseOf(worktree, repoPath, context.firstInputCommit),
          clone: (sha) => hostBaselineWorkspace.clone(worktree, branch, `${context.runId}-sweepbase`, sha),
          remove: (path) => hostBaselineWorkspace.remove(path),
          // No LUNA_BASE_SHA here: a check asked again on the base must answer for the whole suite, not for a change that is not in this clone.
          run: (commands, cwd) => runChecks({ commands, exec: checksExec, cwd, signal: context.signal, env: checkEnv(process.env), services: policy.services, repoPath, trust: trustOf(task), stage: "implementing", timeoutMs: 30 * 60_000, onBlocked }),
        });
        if (("redOnBase" in confirmed && confirmed.redOnBase?.length) || confirmed.quarantined?.length) await context.emit?.("build.sweep_red_on_base", { checks: confirmed.redOnBase ?? [], base: confirmed.base ?? null, ...(confirmed.quarantined?.length ? { quarantined: confirmed.quarantined } : {}) }).catch(() => {});
        // A check red on the base too, with the default branch moved past that base: the card's own commits are replayed onto it once and swept again
        // (DISCOVER-300 began on a develop from before the fix that lets its database tests run here). A conflict or uncommitted work changes nothing.
        if (rebaseAllowed && confirmed.status === "failed" && confirmed.baseRed?.length) {
          const slug = await originSlugOf(worktree).catch(() => null);
          const defaultOf = () => (slug ? github.defaultBranch(slug).catch(() => null) : Promise.resolve(null));
          const moved = await rebaseWhenBaseRed(
            { baseRed: confirmed.baseRed, hasTestsCommit: Boolean(context.testsCommit) },
            {
              card: task.id,
              tried: rebasedOnRedBase,
              probe: () => probeBaseConflict(exec, worktree, repoPath, defaultOf),
              holds: async (tip) => isAncestor(worktree, tip, await headCommit(worktree)),
              dirty: async () => (await dirtyFiles(worktree)).length > 0,
              head: () => headCommit(worktree),
              rebase: () => rebaseOntoDefault(exec, worktree, repoPath, defaultOf, { mergeFallback: false }),
              firstAfter: async (base) => (await commitFiles(worktree, base, "HEAD"))[0]?.sha ?? null,
            },
          );
          if (moved) {
            // The rest of the run, and later runs through the event (Pipeline.firstInputCommitOf), count the card's changes from the new base.
            context.firstInputCommit = moved.base;
            const testsFrom = context.testsCommit;
            if (context.testsCommit && moved.testsCommit) context.testsCommit = moved.testsCommit;
            // The rename of the tests commit is logged, so a later run finds the copy (Pipeline.testsCommitOf).
            const renamed = testsFrom && moved.testsCommit ? { testsFrom, testsCommit: moved.testsCommit } : {};
            await context.emit?.("build.rebased_on_default", { from: moved.from, to: moved.to, base: moved.base, why: "base red", ...renamed }).catch(() => {});
            return sweepCard(context, false);
          }
        }
        return remember(confirmed);
      },
      checkpoint: async (context, worktree, follows) => {
        if (!context.task.branch) return;
        await checkpointPush({ git: Container.get(GIT), exec, branch: context.task.branch, cwd: worktree, follows, signal: context.signal, tip: () => headCommit(worktree), ...(context.emit ? { emit: context.emit } : {}), ...(context.note ? { note: context.note } : {}) });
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
        rebasedCopy,
        branch: currentBranch,
        changedSince: async (worktree, base, files) => (await commitFiles(worktree, base, "HEAD")).flatMap((c) => c.files).filter((f) => files.includes(f)),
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
      // The ticket's repositories when its Jira project spans several: bound once the Jira mapping exists.
      repos: { candidates: (task) => (planDecisions?.repos ? planDecisions.repos.candidates(task) : Promise.resolve([])) },
      policies: { for: (repoPath) => policies.for(repoPath) },
      // The e2e stage's two skips known before the change (FT-001): luna.yaml `qa: none`, or no web surface in the user's checkout.
      browserChecks: async (repoPath) => {
        if (!repoPath) return true;
        if ((await policies.for(repoPath)).qa === "none") return false;
        return detectWeb(Container.get(FS), repoPath);
      },
      ...(graphs ? { graph: graphs.graph, graphReady } : {}),
    }),
    // Setup reads the repo checkout itself (no worktree yet) and proves what it proposes in the image.
    setup: setupRunner({ git: Container.get(GIT), runPack: (context) => runAgent(deps, context, "setup", { checkout: true }), exec: checksExec, rig: proofRig, machinePolicy: config.sandboxPolicy, stateDir: config.stateDir }),
    // ci_watch polls the PR's checks on the host and only calls its pack when one is red.
    ci_watch: ciWatchRunner({
      git: Container.get(GIT),
      process: Container.get(PROCESS),
      github,
      ...githubWatch,
      runPack: (context, ci) => runAgent(deps, context, "ci_watch", { ci }),
      // A conflict the rebase cannot settle goes to the same merge round Deliver uses (declared below, called later).
      resolveConflicts: (context, input) => resolveConflicts!(context, input),
      // A finding's `reproduce` is checked against the repository's own commands, read from the user's checkout (never the card's folder).
      reproduceCommands: async (repoPath) => readRepoCommands(Container.get(FS), repoPath, ((await policies.for(repoPath)).checks ?? []).map((c) => c.run)),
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
          fs: Container.get(FS),
          git: Container.get(GIT),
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
      fs: Container.get(FS),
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
      ...(videoImage ? { scanImages: (dir: string, signal: AbortSignal) => scanImages({ fs: Container.get(FS), sandbox: runSandbox, image: config.runnerVideoImage, limitsOf: async () => sandboxSizeOf(await policies.for(null), "untrusted") }, { id: dir.split("/").pop() ?? "shots", dir, signal }) } : {}),
      video: videoImage
        ? videoPipeline({
            fs: Container.get(FS),
            git: { head: (path) => Container.get(GIT).headCommit(path), reset: (path, ref) => Container.get(GIT).resetWorktree(path, ref) },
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
        run: async (subContext, pack, review, workspace, mounts) => {
          const radius = await radiusOf(subContext.task.repoPath, review);
          return runAgent(deps, subContext, pack, { review, ...(radius.length ? { blastRadius: radius } : {}), ...(workspace ? { workspace } : {}), ...(mounts?.length ? { mounts: [...mounts] } : {}) });
        },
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
      runPack: async (context, review, workspace) => {
        const radius = await radiusOf(context.task.repoPath, review);
        return runAgent(deps, context, "reviewing", { review, ...(radius.length ? { blastRadius: radius } : {}), ...(workspace ? { workspace } : {}) });
      },
      // A big PR's diff as files in a folder of the machine's, mounted read-only for the passes and the compliance lead.
      waitForCi: async (repoPath) => (await policies.for(repoPath)).factory.review.wait_for_ci === "on",
      limits: async (repoPath) => {
        const review = (await policies.for(repoPath)).factory.review;
        return { shardLines: review.shard_lines, maxShards: review.max_shards, licenses: review.licenses };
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
    addressing: prAddressRunner({ git: Container.get(GIT), process: Container.get(PROCESS), github, loop: reviewLoop, policies, evidence: { load: async () => null } }),
    // The watch: the PR is made ready with the pack on it, then watched until a merge is due or a person is needed.
    awaiting_ship: shipWatchRunner({
        git: Container.get(GIT),
        exec,
        github,
        ...(stack ? { stack: { facts: stack.facts, defaultBranch: stack.defaultBranch } } : {}),
        // Ship publishes the task's Evidence Pack once it is complete and its commit is the PR head.
        evidence: { load: evidenceDeps.load, save: saveEvidence, publish: publishByPolicy, store: evidenceStore },
        // Then the PR is watched until it merges: by policy the machine merges it, else a person does.
        stateDir: config.stateDir,
        monitor: shipMonitor({
          git: Container.get(GIT),
          process: Container.get(PROCESS),
          freezePort: Container.get(FREEZE),
          github,
          ...githubWatch,
          ...(stack ? { stack: { facts: stack.facts, defaultBranch: stack.defaultBranch, clearBase: stack.clearBase, restacked: stack.restacked, ...(stack.hasChildren ? { hasChildren: stack.hasChildren } : {}) } } : {}),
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
    shipping: mergeRunner({ git: Container.get(GIT), freezePort: Container.get(FREEZE), github, ...(githubWatch?.trustedBots ? { trustedBots: githubWatch.trustedBots } : {}), ...(stack ? { stack: { facts: stack.facts, defaultBranch: stack.defaultBranch, ...(stack.hasChildren ? { hasChildren: stack.hasChildren } : {}) } } : {}), policies, evidence: { load: evidenceDeps.load }, truth: truth ?? null, stateDir: config.stateDir, ...(graphs?.rebuild ? { onMerged: graphs.rebuild } : {}), get pollMs() {
        return config.shipPoll.intervalMs ?? FACTORY_DEFAULTS.ship.poll_minutes * 60_000;
      } }),
    // The retro, after the merge: its proposal waits at the same state for a person, and a card with nothing to learn closes by itself.
    reviewing_memory: memoryReviewRunner({
      runPack: async (context, ship, factCandidates) => runAgent(deps, context, "reviewing_memory", { history: (await history?.(context.task.id)) ?? null, ...(ship ? { ship } : {}), ...(factCandidates?.length ? { factCandidates } : {}) }),
      // The learned facts that earned a place in the project context: the retro names them, a person approves.
      candidates: async (context) => (context.task.repoPath && economy ? economy.promotable(context.task.repoPath, (await policies.for(context.task.repoPath)).factory.economy) : []),
      stateDir: config.stateDir,
      ...(retroFacts ? { facts: retroFacts } : {}),
      ...(retroGround ? { ground: retroGround } : {}),
      // worth_learning binds late, with the other ship decisions.
      get decide() {
        return shipDecisions.decide;
      },
      overrides: async (repoPath) => (await policies.for(repoPath)).decisions.worth_learning,
    }),
  };
  const resolveConflicts: DeliverDeps["resolveConflicts"] = (context, input) =>
    mergeRound({ git: Container.get(GIT), process: Container.get(PROCESS), github, loop: reviewLoop, policies, evidence: { load: evidenceDeps.load, save: saveEvidence, publish: publishByPolicy, store: evidenceStore }, stateDir: config.stateDir }, context, input);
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
  return { stubReason: null, compliance, docsDrift, real, resolveConflicts, verifyPack, reproduceChecks: reproduceFor, checksExec, proofRig, shipGateProbe: shipGateProbe({ git: Container.get(GIT), freezePort: Container.get(FREEZE), github, ...(githubWatch?.trustedBots ? { trustedBots: githubWatch.trustedBots } : {}), ...(stack ? { stack: { facts: stack.facts, defaultBranch: stack.defaultBranch } } : {}), policies, evidence: { load: evidenceDeps.load }, stateDir: config.stateDir }), agentDeps: { ...(egress ? { egress } : {}), image: config.runnerImage, approvals, repoImages, imageSource, imageEvents, repoImageOf: async (repoPath: string, signal?: AbortSignal) => (await repoImages.ensure(repoPath, signal)).image, credentials, sandbox: (run: SandboxRun) => Container.get(SANDBOX).runSandbox(run), stateDir: config.stateDir, worktreesDir: config.worktreesDir, policies } };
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
