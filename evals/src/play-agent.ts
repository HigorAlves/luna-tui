// The self-test's stand-in for the agent (`pnpm eval check-case`): it makes a golden leg's change in the work folder the way a run would,
// commits it in the scratch repository, and leaves the bundle the factory would leave in out/bundles. Only the self-test calls it: there
// the scratch `.git` is one the host just made and no container has seen, so git may run in it. Never call it after a real run.
import { cpSync, existsSync, mkdirSync } from "node:fs";
import { join } from "node:path";

import { exec } from "@hardness/adapters/process";
import { HOST_GIT } from "@hardness/domain/shared";

import { EVAL_IDENTITY, FIXED_DATE, cleanEnv } from "./workspace.ts";

async function scratch(work: string, args: string[]): Promise<string> {
  const env = cleanEnv({ GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: "/dev/null", GIT_AUTHOR_NAME: EVAL_IDENTITY.name, GIT_AUTHOR_EMAIL: EVAL_IDENTITY.email, GIT_COMMITTER_NAME: EVAL_IDENTITY.name, GIT_COMMITTER_EMAIL: EVAL_IDENTITY.email, GIT_AUTHOR_DATE: FIXED_DATE, GIT_COMMITTER_DATE: FIXED_DATE });
  const out = await exec("git", [...HOST_GIT, "-C", work, "-c", "commit.gpgsign=false", ...args], { env });
  if (out.code !== 0) throw new Error(`git ${args[0]} in the scratch repository failed: ${(out.stderr || out.stdout).trim().slice(0, 500)}`);
  return out.stdout.trim();
}

/**
 * Plays one leg: applies `patch` to the work folder (when there is one), copies `files` (repo path to a host file), commits everything in the
 * scratch repository when `commit` says so, and writes `out/bundles/1.bundle` (start..HEAD) as the factory's bundler does when HEAD moved.
 */
export async function playAgent(options: { work: string; runDir: string; patch?: string | null; files?: Record<string, string>; commit: boolean; message?: string }): Promise<void> {
  const { work } = options;
  if (!existsSync(join(work, ".git"))) throw new Error(`${work} has no scratch repository`);
  const start = await scratch(work, ["rev-parse", "HEAD"]);
  if (options.patch) await scratch(work, ["apply", "--whitespace=nowarn", options.patch]);
  for (const [path, from] of Object.entries(options.files ?? {})) {
    mkdirSync(join(work, path, ".."), { recursive: true });
    cpSync(from, join(work, path));
  }
  if (options.commit) {
    await scratch(work, ["add", "-A"]);
    const staged = await exec("git", [...HOST_GIT, "-C", work, "diff", "--cached", "--quiet"], { env: cleanEnv() });
    if (staged.code !== 0) await scratch(work, ["commit", "-q", "-m", options.message ?? "eval: the golden change"]);
  }
  const head = await scratch(work, ["rev-parse", "HEAD"]);
  if (head === start) return;
  const dir = join(options.runDir, "out", "bundles");
  mkdirSync(dir, { recursive: true });
  await scratch(work, ["bundle", "create", "-q", join(dir, "1.bundle"), `${start}..HEAD`]);
}
