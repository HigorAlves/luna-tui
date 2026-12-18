// The machine's ground: the database migrated, every repository's policy, run traces, and what decisions leave behind.
import { FACTORY_DEFAULTS } from "@hardness/contracts";
import { homedir } from "node:os";
import { basename, join, relative, isAbsolute } from "node:path";
import { configureMachineRepos, configureWorkspacesDir } from "@hardness/adapters/git";
import { createDataSource, poolSizeFor } from "@hardness/adapters/persistence";
import { DecisionLog } from "@hardness/application/agents";
import { DecisionTruth } from "@hardness/application/agents";
import { useTruthSecrets } from "@hardness/application/agents";
import type { LearningPolicy } from "@hardness/application/agents";
import { PolicyStore } from "@hardness/application/projects";
import { ProjectSettings } from "@hardness/application/projects";
import { pgProjectSettings } from "@hardness/adapters/persistence";
import { blobAt, defaultBranchCommit, originAnswer } from "@hardness/adapters/git";
import { GITHUB_HOST } from "@hardness/domain/projects";
import { sandboxPolicyNotes } from "../config.ts";
import { machineSecrets } from "./machine-secrets.ts";
import { watchLaminar } from "./telemetry.ts";
import type { Machine } from "./machine.ts";

/** A checkout's address is asked of git again after this long. */
const ADDRESS_MS = 60_000;

/** Whether `path` is `root` or inside it. */
const isWithin = (root: string, path: string): boolean => {
  const rel = relative(root, path);
  return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel));
};

export async function buildBase(m: Machine): Promise<Pick<Machine, "db" | "policies" | "telemetry" | "decisionLog" | "decisionTruth" | "repoKeepsTruth" | "learningOf" | "secretsNow" | "repoAddressOf">> {
  const { config } = m;
  // Each card has a git directory of the machine's own here, never mounted into a container.
  configureMachineRepos(join(config.stateDir, "repos"));
  configureWorkspacesDir(config.worktreesDir);
  const db = createDataSource(config.databaseUrl, poolSizeFor(config.maxConcurrentTasks));
  await db.initialize();
  const applied = await db.runMigrations();
  if (applied.length > 0) {
    console.log(`applied migrations: ${applied.map((m) => m.name).join(", ")}`);
  }

  // Asked at each reading of a repository's policy: git is not started every time.
  const addresses = new Map<string, { at: number; repo: string }>();
  // The address git says, or a throw when git could not say (the settings keep the last address then); a definitive "none" is null.
  const askedAddress = async (repoPath: string): Promise<string | null> => {
    const kept = addresses.get(repoPath);
    if (kept && Date.now() - kept.at < ADDRESS_MS) return kept.repo;
    const answer = await originAnswer(repoPath);
    if (!answer) throw new Error("git could not say the checkout's origin");
    if (!answer.slug) {
      addresses.delete(repoPath);
      return null;
    }
    const repo = `${GITHUB_HOST}/${answer.slug}`;
    addresses.set(repoPath, { at: Date.now(), repo });
    return repo;
  };
  const repoAddressOf = (repoPath: string): Promise<string | null> => askedAddress(repoPath).catch(() => null);

  /** Every repository's settings, in the database by address: its luna.yaml is imported once, from the default branch of its checkout, the first time the machine sees it, and never read again. */
  for (const line of sandboxPolicyNotes(config.sandboxPolicy, { relay: config.egress.relay }).warnings) console.warn(line);
  // The machine's own checkout of an address is known once the pipeline is built (`m.checkoutOf`); until then the folder that asks is read.
  const settings = new ProjectSettings({ store: pgProjectSettings(db), addressOf: askedAddress, checkoutOf: async (repo) => (m.checkoutOf ? m.checkoutOf(repo) : null), git: { defaultBranchCommit, blobAt }, workFolder: (path) => isWithin(config.worktreesDir, path) });
  const policies = new PolicyStore({ machinePolicy: config.sandboxPolicy, settings });
  /** Run traces: a local Laminar (`MACHINE_TRACES`, `LMNR_*`); the no-op without a key. Built before
   *  the pipeline so the first stage run after boot is traced. */
  const tracesOffWhy = process.env.MACHINE_TRACES?.trim() ? "MACHINE_TRACES=off" : "no trace key";
  const telemetry = await watchLaminar(config.traces, { timer: true, reason: tracesOffWhy });
  if (config.traces.mode === "off") console.log(`traces off: ${tracesOffWhy}; decision records and ground truth are still kept`);
  /** What each decision pack call leaves (context, answer, verdicts), for evals; off with MACHINE_DECISIONS=off. */
  const decisionLog = new DecisionLog({ stateDir: config.stateDir, enabled: config.decisions.enabled });
  /** What later facts say a decision should have been, written onto its record; each is a `decision.truth` event on the task. */
  // Every ground-truth file passes the machine's secret values and the token shapes before it is written.
  const secretsNow = () => machineSecrets(config, process.env, homedir(), m.serviceCredentials.secrets());
  useTruthSecrets(secretsNow);
  const decisionTruth = new DecisionTruth(decisionLog, {
    // `learning.truth: false` in a card's repository: nothing is learned from that card.
    allowed: async (fact) => (fact.taskId ? (await learningOf(fact.taskId)).learning.truth : fact.repoPath ? repoKeepsTruth(fact.repoPath) : true), told: async (e) => void (e.taskId && (await m.pipeline.logDecisionTruth(e.taskId, e))) });
  // The machine looks for the collector again by itself and says each change; only the note on the default mode is said here.
  if (config.traces.mode !== "off" && config.traces.note) console.log(config.traces.note);
  /** False when a repository's `luna.yaml` says `learning.truth: false`; true when it says nothing or cannot be read. */
  async function repoKeepsTruth(repoPath: string): Promise<boolean> {
    return (await policies.for(repoPath).catch(() => null))?.factory.learning.truth ?? true;
  }
  /** A card's repository: its folder name and the `learning` section of its `luna.yaml`; the defaults for a call that names no card or a card with no repository. */
  async function learningOf(taskId: string | undefined): Promise<{ repo: string | null; learning: LearningPolicy }> {
    const repoPath = taskId ? (await m.pipeline.get(taskId).catch(() => null))?.repoPath ?? null : null;
    if (!repoPath) return { repo: null, learning: FACTORY_DEFAULTS.learning };
    return { repo: basename(repoPath), learning: (await policies.for(repoPath)).factory.learning };
  }
  return { db, policies, telemetry, decisionLog, decisionTruth, repoKeepsTruth, learningOf, secretsNow, repoAddressOf };
}
