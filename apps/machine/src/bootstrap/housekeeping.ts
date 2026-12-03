// The nightly housekeeping, once at boot and then daily.
import { FACTORY_DEFAULTS } from "@hardness/contracts";
import { removeLeftovers } from "@hardness/adapters/git";
import { checkGit } from "@hardness/adapters/git";
import { pruneOldRuns, prunePackRuns, pruneTombstones, TOMBSTONE_RETENTION_DAYS } from "@hardness/adapters/persistence";
import { evidenceRetentionDays, sweepEvidenceStore } from "@hardness/application/evidence";
import { expireKept } from "@hardness/application/sandbox";
import { openTaskIdsOf, pruneLearning } from "@hardness/application/agents";
import { sweepImages, sweepJiraIntakeRuns, sweepRunFolders, sweepSlackTriageRuns, sweepTaskState, sweepWorktrees } from "@hardness/application/ops";
import { GIT, PROCESS } from "@hardness/application/shared";
import { Container } from "../container.ts";
import type { Machine } from "./machine.ts";

export async function startHousekeeping(m: Machine): Promise<void> {
  const { config, db, policies } = m;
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
      const swept = await sweepWorktrees(db, config.worktreeRetentionDays, { git: Container.get(GIT), process: Container.get(PROCESS) });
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
      const removed = await sweepImages((command, args) => Container.get(PROCESS).exec(command, args));
      return removed.length > 0 ? `untagged ${removed.join(", ")}` : null;
    });
  }
  // A transient hiccup here must not stop the machine from serving; tomorrow's pass retries.
  await sweep();
  setInterval(() => void sweep(), 24 * 60 * 60 * 1000).unref();
}
