// What Verify needs to ask "does this check fail on the base too?": the test files a red run names, and the same check narrowed to those files,
// so the base re-run costs a few seconds and not the whole suite. Pure; the stage runs the commands.
import { failingFilesOfRunners, narrowedByRunner, plainPath } from "./narrow-runners.ts";

const COLOUR = /\u001b\[[0-9;]*m/g;
/** A failing test file: `FAIL file.test.ts > name`, with an optional `|project|` label before the file. */
const FAIL_LINE = /\bFAIL\s+(?:\|[^|\s]*\|\s+)?([\w@./-]+\.(?:test|spec)\.\w+)/;
/** Past this many failing files the cause is not one test: an environment fault (no database) fails them all, and the whole check is the better question. */
export const FILES_CAP = 20;
/** Turbo's prefix on every line a package's task prints: `@scope/pkg:test:unit: `. A file it names is relative to that package. */
const TURBO_PREFIX = /^(@?[\w.-]+(?:\/[\w.-]+)?):[\w:-]+:\s/;

/** The test files a check's output names as failing, once each, in order; empty when none is named or there are more than `FILES_CAP`. */
export function failingTestFiles(text: string): string[] {
  const files = new Set<string>();
  const clean = text.replace(COLOUR, "");
  for (const line of clean.split("\n")) {
    const match = FAIL_LINE.exec(line);
    if (!match) continue;
    // Under turbo a file is its package's (DISC-53: nine lambdas have a src/app.test.ts): named with the package, it is never another's, and
    // `narrowedArgv` refuses the name, so the base runs the whole check.
    const pkg = TURBO_PREFIX.exec(line)?.[1];
    files.add(pkg ? `${pkg}:${match[1]!}` : match[1]!);
  }
  for (const file of failingFilesOfRunners(clean)) files.add(file);
  return files.size > FILES_CAP ? [] : [...files];
}

const quote = (value: string): string => `'${value}'`;
/** A script a package manager runs, with its arguments and no shell syntax of its own. */
const PLAIN_SCRIPT = /^(?:cd '[^']*' && )?(pnpm|yarn|bun|npm|npx)\s[^|;&<>`$()\n]*$/;
const SAFE_FILE = /^[\w@./ -]+$/;

/**
 * The check's command with the files appended, so only those files run; null when the line cannot be narrowed safely (a pipeline, several
 * commands, a runner that is not a package manager, a file name that could be read as an option or a quote), and then the whole check runs.
 * A test script takes its files after its name (pnpm, yarn, bun); npm needs `--` first.
 */
/** A turbo check's line: the variables it sets, the package manager turbo runs through, and the task. */
// npx runs the repository's own turbo (node_modules/.bin), as yarn and pnpm do.
const TURBO_LINE = /^((?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)*)(yarn|pnpm|npx)\s+turbo\s+run\s+([\w:.-]+)(?:\s|$)/;
/** A test file a turbo task's output named, with its package (`failingTestFiles`). */
const QUALIFIED = /^(@?[\w.-]+(?:\/[\w.-]+)?):(.+)$/;

/**
 * A turbo check narrowed to its one package and the failing files: `<pm> turbo run <task> --filter=<pkg> -- <files>`, with the variables the line
 * set kept. Null when the files are of more than one package, carry no package, or the line is not turbo's.
 */
function narrowedTurbo(line: string, files: string[]): string[] | null {
  const turbo = TURBO_LINE.exec(line);
  if (!turbo) return null;
  const parsed = files.map((f) => QUALIFIED.exec(f));
  if (parsed.some((m) => !m)) return null;
  const packages = new Set(parsed.map((m) => m![1]!));
  if (packages.size !== 1) return null;
  const [pkg] = [...packages];
  const paths = parsed.map((m) => m![2]!);
  if (!paths.every((f) => SAFE_FILE.test(f) && !f.startsWith("-")) || !/^@?[\w.-]+(?:\/[\w.-]+)?$/.test(pkg!)) return null;
  const [, env = "", manager, task] = turbo;
  // Still through turbo, filtered to the one package, the files passed to its task after `--`: the packages the task depends on are built first,
  // which a run of the package's own script would skip (DISC-53: in a fresh clone the narrowed run could not start, no dist/ for vitest-config).
  return ["sh", "-c", `${env}${manager} turbo run ${task} --output-logs=errors-only --filter=${quote(pkg!)} -- ${paths.map(quote).join(" ")}`];
}

export function narrowedArgv(argv: string[], files: string[]): string[] | null {
  if (files.length === 0) return null;
  if (argv[0] === "sh" && argv[1] === "-c" && argv.length === 3 && TURBO_LINE.test(argv[2]!)) return narrowedTurbo(argv[2]!, files);
  const byRunner = narrowedByRunner(argv, files);
  if (byRunner) return byRunner;
  if (!files.every((f) => SAFE_FILE.test(f) && !f.startsWith("-"))) return null;
  if (argv[0] === "sh" && argv[1] === "-c" && argv.length === 3) {
    const match = PLAIN_SCRIPT.exec(argv[2]!);
    if (!match) return null;
    const dashes = match[1] === "npm" ? " --" : "";
    return ["sh", "-c", `${argv[2]}${dashes} ${files.map(quote).join(" ")}`];
  }
  if (argv[0] && ["pnpm", "yarn", "bun", "npm", "npx"].includes(argv[0])) return [...argv, ...(argv[0] === "npm" ? ["--"] : []), ...files];
  return null;
}

/**
 * Whether a failing test file (as `failingTestFiles` names it) is one `changed` (the repository-relative paths of the change and of what depends on it)
 * reaches: the path itself, the path under the check's own folder `cwd`, or any changed path that ends with it after a `/` (a file under a turbo package
 * prefix carries no folder, so a same-named changed file in any package counts). With the change's files unknown nothing can be placed, and the file
 * counts as the change's.
 */
export function touchesChange(file: string, changed: readonly string[] | null, cwd?: string): boolean {
  if (changed === null) return true;
  const path = QUALIFIED.exec(file)?.[2] ?? file;
  const inFolder = cwd && cwd !== "." ? `${cwd.replace(/\/+$/, "")}/${path}` : null;
  return changed.some((c) => c === path || c === inFolder || c.endsWith(`/${path}`));
}

/** Turbo's summary line of the tasks that failed: `Failed:    @scope/pkg#test:unit`, several separated by commas. */
const FAILED_TASKS = /^\s*Failed:\s+(.+)$/;
const TASK = /^(@?[\w.-]+(?:\/[\w.-]+)?)#([\w:.-]+)$/;

/** The turbo tasks a red check's output names as failed (`pkg#task`), once each, in order; empty when none, or more than `FILES_CAP`. A task can fail with
 *  every test file passing (an error after the test environment closed), so no file is named, but the task is. */
export function failingTurboTasks(text: string): string[] {
  const tasks = new Set<string>();
  for (const line of text.replace(COLOUR, "").split("\n")) {
    const match = FAILED_TASKS.exec(line);
    if (!match) continue;
    for (const name of match[1]!.split(",").map((t) => t.trim())) if (TASK.test(name)) tasks.add(name);
  }
  return tasks.size > FILES_CAP ? [] : [...tasks];
}

/** A turbo check narrowed to the packages whose task failed: `<pm> turbo run <task> --filter=<pkg>...`, with the variables the line set kept. Null when
 *  the line is not turbo's, a failed task is not the line's task, a name is unsafe, or no task is given. */
export function narrowedTurboTasks(argv: string[], tasks: string[]): string[] | null {
  if (tasks.length === 0 || argv[0] !== "sh" || argv[1] !== "-c" || argv.length !== 3) return null;
  const turbo = TURBO_LINE.exec(argv[2]!);
  if (!turbo) return null;
  const [, env = "", manager, task] = turbo;
  const parsed = tasks.map((t) => TASK.exec(t));
  if (parsed.some((m) => !m || m[2] !== task)) return null;
  const packages = [...new Set(parsed.map((m) => m![1]!))];
  return ["sh", "-c", `${env}${manager} turbo run ${task} --output-logs=errors-only ${packages.map((p) => `--filter=${quote(p)}`).join(" ")}`];
}

/** A check's own `narrow` line with its one `{files}` replaced by the quoted files; null when the line has not exactly one `{files}` or a file is not a plain relative path. */
export function narrowLine(narrow: string, files: string[]): string | null {
  if (files.length === 0 || narrow.split("{files}").length !== 2 || !files.every(plainPath)) return null;
  return narrow.replace("{files}", () => files.map(quote).join(" "));
}
