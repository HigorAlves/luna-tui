// The machine's own run of the tests the writer tagged: the repo's test checks, narrowed to those files, in the card's sandbox. The judge reads what
// the runner printed, not the writer's account of it. A check that cannot be narrowed safely is not run: this never runs a whole suite.
import type { CheckSpec, ServiceSpec } from "@hardness/contracts";
import { checkCommand } from "@hardness/domain/verify";
import { narrowLine, narrowedArgv } from "@hardness/domain/verify";
import type { Trust } from "@hardness/domain/shared";
import { changedSince } from "@application/sandbox/install.ts";
import { runChecks } from "@application/verify/stages/sweep.ts";

/** The whole run may take this long; the tagged files are a few tests. */
const RUN_TAGGED_MS = 10 * 60_000;
/** Lint, type and format checks run no tests. */
const GATE_NAME = /lint|type-?check|tsc|format|fmt|prettier|eslint|biome/i;
const TEST_CHECK = /test|spec|pytest|vitest|jest/i;

export interface RunTaggedDeps {
  exec: Parameters<typeof runChecks>[0]["exec"];
  policy: (repoPath: string) => Promise<{ checks: CheckSpec[] | null; services: Record<string, ServiceSpec> }>;
  timeoutMs?: number;
  /** What puts the worktree back after the run: git's dirty lines, the tracked files at a commit, and the untracked paths to delete. Without it the run's files stay. */
  tree?: {
    dirtyFiles(path: string): Promise<string[]>;
    restoreFiles(path: string, ref: string, files: string[]): Promise<void>;
    head(path: string): Promise<string>;
    removeFiles(path: string, files: string[]): Promise<void>;
  };
}

/** Puts back what the run changed: the untracked files it made go, the tracked files it changed return to the commit. What was dirty before the run (the writer's tests) stays. */
async function putBack(tree: NonNullable<RunTaggedDeps["tree"]>, worktree: string, before: string[]): Promise<void> {
  const after = await tree.dirtyFiles(worktree);
  const had = new Set(before);
  // A quoted path (git quotes odd names) cannot be read safely here, so it stays.
  const made = after.filter((l) => l.startsWith("??") && !had.has(l)).map((l) => l.slice(3)).filter((p) => !p.startsWith('"'));
  const changed = changedSince(before, after);
  if (changed.length > 0) await tree.restoreFiles(worktree, await tree.head(worktree), changed);
  if (made.length > 0) await tree.removeFiles(worktree, made);
}

export async function runTaggedChecks(
  deps: RunTaggedDeps,
  input: { worktree: string; repoPath: string; files: string[]; env: NodeJS.ProcessEnv; trust?: Trust; signal?: AbortSignal; onBlocked?: Parameters<typeof runChecks>[0]["onBlocked"] },
): Promise<{ text: string } | null> {
  try {
    const { checks, services } = await deps.policy(input.repoPath);
    const commands = (checks ?? [])
      .filter((c) => !GATE_NAME.test(c.name) && (TEST_CHECK.test(c.name) || TEST_CHECK.test(c.run)))
      .flatMap((c) => {
        // A check that runs in a folder reads its files relative to it.
        const folder = c.cwd && c.cwd !== "." ? `${c.cwd.replace(/\/+$/, "")}/` : "";
        const own = folder ? input.files.filter((f) => f.startsWith(folder)).map((f) => f.slice(folder.length)) : input.files;
        if (own.length === 0) return [];
        // The check's own line says how to run a few files (a setup file first, say); it wins over the machine's guess.
        const line = c.narrow ? narrowLine(c.narrow, own) : null;
        if (c.narrow && !line) return [];
        const base = checkCommand(line ? { ...c, run: line } : c);
        const argv = line ? base.argv : narrowedArgv(base.argv, own);
        return argv ? [{ ...base, argv, cmd: argv[argv.length - 1]! }] : [];
      });
    if (commands.length === 0) return null;
    const before = deps.tree ? await deps.tree.dirtyFiles(input.worktree).catch(() => null) : null;
    const run = await runChecks({ commands, exec: deps.exec, cwd: input.worktree, env: input.env, services, repoPath: input.repoPath, stage: "implementing", timeoutMs: deps.timeoutMs ?? RUN_TAGGED_MS, ...(input.trust ? { trust: input.trust } : {}), ...(input.signal ? { signal: input.signal } : {}), ...(input.onBlocked ? { onBlocked: input.onBlocked } : {}) }).finally(() => (deps.tree && before ? putBack(deps.tree, input.worktree, before).catch(() => {}) : undefined));
    if (run.aborted || run.missingTool) return null;
    const texts = commands.flatMap((c) => run.ended?.[c.name]?.text ?? []);
    return texts.length > 0 ? { text: texts.join("\n") } : null;
  } catch {
    return null;
  }
}
