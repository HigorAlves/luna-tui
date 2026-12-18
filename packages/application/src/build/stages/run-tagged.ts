// The machine's own run of the tests the writer tagged: the repo's test checks, narrowed to those files, in the card's sandbox. The judge reads what
// the runner printed, not the writer's account of it. A check that cannot be narrowed safely is not run: this never runs a whole suite.
import type { CheckSpec, ServiceSpec } from "@hardness/contracts";
import { checkCommand } from "@hardness/domain/verify";
import { narrowedArgv } from "@hardness/domain/verify";
import type { Trust } from "@hardness/domain/shared";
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
        const base = checkCommand(c);
        const argv = narrowedArgv(base.argv, own);
        return argv ? [{ ...base, argv, cmd: argv[argv.length - 1]! }] : [];
      });
    if (commands.length === 0) return null;
    const run = await runChecks({ commands, exec: deps.exec, cwd: input.worktree, env: input.env, services, repoPath: input.repoPath, stage: "implementing", timeoutMs: deps.timeoutMs ?? RUN_TAGGED_MS, ...(input.trust ? { trust: input.trust } : {}), ...(input.signal ? { signal: input.signal } : {}), ...(input.onBlocked ? { onBlocked: input.onBlocked } : {}) });
    if (run.aborted || run.missingTool) return null;
    const texts = commands.flatMap((c) => run.ended?.[c.name]?.text ?? []);
    return texts.length > 0 ? { text: texts.join("\n") } : null;
  } catch {
    return null;
  }
}
