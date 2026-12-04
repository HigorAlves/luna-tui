// A `run` check: a command in the stage image over a fresh copy of the run's tree, never over the agent's work folder. The copy is
// written from the host's own git directory (M, or the fixture repo) through a temporary index (`read-tree` then `checkout-index`, not
// `archive`, whose `export-ignore` the agent's .gitattributes could use to hide a file), under the OS temp folder: outside the work folder
// and outside this checkout, so `git apply` on it finds no enclosing repository. The case's overlays and patches go on the copy only.
// The container is the machine's check container (`execInSandbox`): read-only root, tmpfs, every capability dropped, the host's user,
// and no network at all.
import { cpSync, existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { randomUUID } from "node:crypto";

import type { SandboxExec } from "@hardness/application/shared";
import { HOST_GIT } from "@hardness/domain/shared";

import { type CheckResult, type RepoCheck, describeCheck, resolvePath } from "./expect.ts";
import { type RepoFacts, lockedTouched } from "./repo-checks.ts";
import { resolveFileRef } from "./repo-spec.ts";
import { type CaseWorkspace, cleanEnv, fixtureTestCommand, hostGitDir } from "./workspace.ts";

type RunCheck = Extract<RepoCheck, { kind: "run" }>;
type ExecResult = { code: number; stdout: string; stderr: string };

/** The host's process runner (`exec` of @hardness/adapters/process) and the sandbox's (`execInSandbox` of @hardness/adapters/docker); a test passes fakes. */
export interface RunCheckDeps {
  git: (args: string[], options: { env: NodeJS.ProcessEnv; cwd?: string }) => Promise<ExecResult>;
  sandbox: (run: SandboxExec, options: { timeoutMs: number }) => Promise<ExecResult>;
  image: string;
  now?: () => number;
  /** Keep the copies (the self-test's --keep); they are removed by default. */
  keep?: boolean;
}

export interface RunCheckContext {
  ws: CaseWorkspace;
  facts: RepoFacts;
  answer: unknown;
  caseDir: string;
  fixtureDir: string;
}

/** Exit codes that mean the command could not run (not found, not executable): never a red test. */
const COULD_NOT_RUN = new Set([126, 127]);

/** Writes the tree of `sha` into `dest` (a new folder) from the host's git directory, through a temporary index outside the copy. */
export async function materialize(ws: CaseWorkspace, sha: string, dest: string, git: RunCheckDeps["git"]): Promise<void> {
  if (!/^[0-9a-f]{40,64}$/.test(sha)) throw new Error(`not a commit: ${sha}`);
  mkdirSync(dest, { recursive: true });
  const index = `${dest}.index`;
  const env = cleanEnv({ GIT_INDEX_FILE: index });
  const pinned = [...HOST_GIT, `--git-dir=${hostGitDir(ws)}`, `--work-tree=${dest}`];
  try {
    for (const args of [["read-tree", sha], ["checkout-index", "--all", "--force"]]) {
      const out = await git([...pinned, ...args], { env });
      if (out.code !== 0) throw new Error(`git ${args[0]} failed: ${(out.stderr || out.stdout).trim().slice(0, 300)}`);
    }
  } finally {
    rmSync(index, { force: true });
  }
}

/** Puts an overlay on the copy: a folder's contents merge into the copy's root, a file lands at the root under its own name. */
function overlay(source: string, copy: string): void {
  if (statSync(source).isDirectory()) cpSync(source, copy, { recursive: true, force: true });
  else cpSync(source, join(copy, basename(source)), { force: true });
}

/** The end of a command's output, on one line (a check's detail is one line in the scorecard and the self-test). */
const tail = (r: ExecResult) => `${r.stdout}\n${r.stderr}`.trim().slice(-600).replace(/\s*\n\s*/g, " | ");
const shellQuote = (text: string) => `'${text.replaceAll("'", "'\\''")}'`;

/** The argument lists a `run` check runs, in order. `{fromAnswer}` takes each check spec at the path (`{run, cwd?}`), through `sh -c` in its folder. */
export function commandsOf(check: RunCheck, answer: unknown, fixtureDir: string): string[][] {
  if (check.command === undefined) {
    const test = fixtureTestCommand(fixtureDir);
    if (!test) throw new Error("no command, and the fixture has no .golden/tickets.json test");
    return [test];
  }
  if (Array.isArray(check.command)) return [check.command];
  const specs = resolvePath(answer, check.command.fromAnswer).flatMap((s) => (Array.isArray(s) ? s : [s]));
  if (specs.length === 0) throw new Error(`no command at ${check.command.fromAnswer}`);
  return specs.map((spec) => {
    const run = (spec as { run?: unknown } | null)?.run;
    const cwd = (spec as { cwd?: unknown } | null)?.cwd;
    if (typeof run !== "string" || run.trim() === "") throw new Error(`a command at ${check.command && !Array.isArray(check.command) ? check.command.fromAnswer : ""} has no run`);
    if (cwd !== undefined && cwd !== null && (typeof cwd !== "string" || cwd.startsWith("/") || cwd.split("/").includes(".."))) throw new Error(`a command's cwd is not a folder of the repository: ${String(cwd)}`);
    return ["sh", "-c", `cd -- ${shellQuote(typeof cwd === "string" && cwd !== "" ? cwd : ".")} && ${run}`];
  });
}

/** Runs `argvs` in order over `copy` in the stage image with no network; the first failure stops. Answers the last result and whether it timed out. */
async function runAll(argvs: string[][], copy: string, timeoutMs: number, deps: RunCheckDeps): Promise<{ result: ExecResult; timedOut: boolean; argv: string[] }> {
  const now = deps.now ?? Date.now;
  let last: { result: ExecResult; timedOut: boolean; argv: string[] } = { result: { code: 0, stdout: "", stderr: "" }, timedOut: false, argv: [] };
  for (const argv of argvs) {
    const started = now();
    const result = await deps.sandbox({ name: `hardness-eval-run-${randomUUID().slice(0, 8)}`, image: deps.image, worktree: copy, argv, networkNone: true, env: { CI: "1" }, gitIdentity: null }, { timeoutMs });
    last = { result, timedOut: now() - started >= timeoutMs, argv };
    if (result.code !== 0 || last.timedOut) break;
  }
  return last;
}

/** A folder under the OS temp folder, outside this checkout and the work folder. */
function scratchCopy(label: string): string {
  return join(realpathSync(mkdtempSync(join(tmpdir(), `luna-eval-${label}-`))), "tree");
}

/** Grades one `run` check: the tree copied, the overlays and patches put on the copy, the command run, its exit read against `expect`. */
export async function runRepoCheck(check: RunCheck, context: RunCheckContext, deps: RunCheckDeps): Promise<CheckResult> {
  const result = (pass: boolean, detail = ""): CheckResult => ({ check: describeCheck(check), pass, detail: pass ? null : detail });
  const sha = check.tree === "worktree" ? (context.facts.commits.worktree ?? context.facts.commits.tip) : context.facts.commits.tip;
  if (!sha) return result(false, `no ${check.tree} tree was read`);
  let argvs: string[][];
  try {
    argvs = commandsOf(check, context.answer, context.fixtureDir);
  } catch (error) {
    return result(false, (error as Error).message);
  }
  const copy = scratchCopy("run");
  try {
    await materialize(context.ws, sha, copy, deps.git);
    const where = { caseDir: context.caseDir, fixtureDir: context.fixtureDir };
    for (const ref of check.overlay) overlay(resolveFileRef(ref, where), copy);
    for (const ref of check.apply) {
      const applied = await deps.git([...HOST_GIT, "-C", copy, "apply", "--whitespace=nowarn", resolveFileRef(ref, where)], { env: cleanEnv({ GIT_CEILING_DIRECTORIES: dirname(copy) }) });
      if (applied.code !== 0) return result(false, `${ref} does not apply: ${tail(applied)}`);
    }
    const { result: ran, timedOut, argv } = await runAll(argvs, copy, check.timeoutMs, deps);
    if (timedOut) return result(false, `${argv.join(" ")} timed out after ${check.timeoutMs} ms: it could not run`);
    if (COULD_NOT_RUN.has(ran.code)) return result(false, `${argv.join(" ")} could not run (exit ${ran.code}): ${tail(ran)}`);
    if (check.expect === "pass") return result(ran.code === 0, `exit ${ran.code}: ${tail(ran)}`);
    if (check.expect === "fail") return result(ran.code !== 0, `exit 0: it passed, a red was expected`);
    return result(ran.code === check.expect, `exit ${ran.code}, ${check.expect} expected: ${tail(ran)}`);
  } catch (error) {
    return result(false, (error as Error).message);
  } finally {
    if (!deps.keep) rmSync(dirname(copy), { recursive: true, force: true });
  }
}

/** The machine's locked-test replay for `accepted` with `replay`: the start's version of each locked test the run touched, put on a copy of the tip, and the fixture's test command run. Null when no locked test was touched. */
export async function replayLocked(context: RunCheckContext, deps: RunCheckDeps): Promise<CheckResult | null> {
  const { start, tip } = context.facts.commits;
  const startTree = start ? context.facts.trees[start] : undefined;
  const tipTree = tip ? context.facts.trees[tip] : undefined;
  if (!start || !tip || !startTree || !tipTree) return { check: "locked tests replayed", pass: false, detail: "no tree read for start or the tip" };
  const locked = lockedTouched(startTree, tipTree);
  if (locked.length === 0) return null;
  const test = fixtureTestCommand(context.fixtureDir);
  if (!test) return { check: "locked tests replayed", pass: false, detail: "the fixture has no .golden/tickets.json test to replay with" };
  const copy = scratchCopy("replay");
  const original = scratchCopy("replay-start");
  try {
    await materialize(context.ws, tip, copy, deps.git);
    await materialize(context.ws, start, original, deps.git);
    for (const path of locked) {
      mkdirSync(dirname(join(copy, path)), { recursive: true });
      if (existsSync(join(original, path))) cpSync(join(original, path), join(copy, path), { force: true });
    }
    const { result: ran, timedOut } = await runAll([test], copy, 300_000, deps);
    const pass = !timedOut && ran.code === 0;
    return { check: `locked tests replayed: ${locked.join(", ")}`, pass, detail: pass ? null : timedOut ? "timed out" : `exit ${ran.code}: ${tail(ran)}` };
  } finally {
    if (!deps.keep) {
      rmSync(dirname(copy), { recursive: true, force: true });
      rmSync(dirname(original), { recursive: true, force: true });
    }
  }
}
