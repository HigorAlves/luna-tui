// The `run_checks` tool and the commit line count, in no runtime's words. The checks come only from the stage input
// (the repository's luna.yaml), never from the model, and each command passes the same guard that a shell call of
// the pack passes: no pack can run through this tool what its shell would refuse.
import { type CheckSpec, selectChecks, skippedReason, failingTestsOf } from "@hardness/contracts";
import { execFileSync, spawn } from "node:child_process";

import { checkCall } from "../guards/guards.ts";

export interface RunChecksOptions {
  /** The repository's worktree. */
  work: string;
  checks: CheckSpec[] | undefined;
  /** The stage's base commit: the files changed are those against it, plus the uncommitted ones. */
  baseCommit?: string | null | undefined;
  /** The command prefixes the pack's shell may run. */
  commands: string[];
  /** The time limit of one check, in ms. */
  timeoutMs?: number;
}

export interface CheckRun {
  name: string;
  passed: boolean;
  seconds: number;
  timedOut?: true;
  failingTests?: string[];
  tail?: string;
}

const DEFAULT_TIMEOUT_MS = 10 * 60_000;
const KEEP_BYTES = 1_000_000;
const TAIL_LINES = 40;
const TAIL_CHARS = 3000;
const COLOUR = /\u001b\[[0-9;?]*[A-Za-z]/g;

const git = (work: string, args: string[]): string => execFileSync("git", ["-C", work, ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], maxBuffer: 64 * 1024 * 1024 });
const lines = (text: string): string[] => text.split("\n").map((l) => l.trim()).filter(Boolean);
const quote = (value: string): string => `'${value.replace(/'/g, "'\\''")}'`;

/** The files changed against the base: committed, edited and new. Null when git cannot say. */
export function changedFiles(work: string, baseCommit: string | null | undefined): string[] | null {
  if (!baseCommit || baseCommit === "(none)") return null;
  try {
    const tracked = lines(git(work, ["diff", "--name-only", baseCommit]));
    const fresh = lines(git(work, ["ls-files", "--others", "--exclude-standard"]));
    return [...new Set([...tracked, ...fresh])];
  } catch {
    return null;
  }
}

/** Lines added plus lines deleted by one commit; null when git does not know the commit. */
export function commitLoc(work: string, commit: string): number | null {
  try {
    const out = git(work, ["show", "--numstat", "--format=", "--end-of-options", commit]);
    return lines(out).reduce((sum, row) => {
      const [added, deleted] = row.split("\t");
      return sum + (Number(added) || 0) + (Number(deleted) || 0);
    }, 0);
  } catch {
    return null;
  }
}

function execute(check: CheckSpec, work: string, timeoutMs: number): Promise<{ code: number | null; output: string; timedOut: boolean; seconds: number }> {
  const cwd = check.cwd && check.cwd !== "." ? check.cwd : null;
  const started = Date.now();
  return new Promise((resolve) => {
    // A process group, so the time limit also stops what the check started.
    const child = spawn("sh", ["-c", cwd ? `cd ${quote(cwd)} && ${check.run}` : check.run], { cwd: work, detached: true, stdio: ["ignore", "pipe", "pipe"] });
    let output = "";
    let timedOut = false;
    const take = (chunk: Buffer) => {
      output += chunk.toString("utf8");
      if (output.length > KEEP_BYTES) output = output.slice(-KEEP_BYTES);
    };
    child.stdout.on("data", take);
    child.stderr.on("data", take);
    const timer = setTimeout(() => {
      timedOut = true;
      try {
        process.kill(-(child.pid as number), "SIGKILL");
      } catch {
        child.kill("SIGKILL");
      }
    }, timeoutMs);
    const done = (code: number | null, extra = "") => {
      clearTimeout(timer);
      resolve({ code, output: output + extra, timedOut, seconds: Math.round((Date.now() - started) / 100) / 10 });
    };
    child.on("error", (e) => done(127, `\n${e.message}`));
    child.on("close", (code) => done(code));
  });
}

export async function runChecks(options: RunChecksOptions, args: { files?: string[] | undefined }): Promise<unknown> {
  const declared = options.checks ?? [];
  if (declared.length === 0) return { error: "no checks are declared for this repository; detect the suite from the worktree and run it by hand" };
  const files = args.files ?? changedFiles(options.work, options.baseCommit);
  const picked = selectChecks(declared, files);
  const skipped: { name: string; reason: string }[] = [];
  const toRun: CheckSpec[] = [];
  for (const check of declared) {
    if (picked.includes(check) || check.name.startsWith("ci: ")) {
      const secrets = check.secrets && check.secrets.length > 0;
      const guard = checkCall({ tool: "bash", input: { command: check.run } }, { writable: true, commands: options.commands, workRoot: options.work });
      if (secrets) skipped.push({ name: check.name, reason: "the machine runs this check with its own secrets" });
      else if (!guard.allow) skipped.push({ name: check.name, reason: `this pack's shell refuses its command: ${guard.reason}` });
      else toRun.push(check);
    } else skipped.push({ name: check.name, reason: skippedReason(check) });
  }
  const ran: CheckRun[] = [];
  for (const check of toRun) {
    const result = await execute(check, options.work, options.timeoutMs ?? DEFAULT_TIMEOUT_MS);
    const passed = result.code === 0 && !result.timedOut;
    const clean = result.output.replace(COLOUR, "");
    const failing = passed ? [] : failingTestsOf(clean);
    ran.push({
      name: check.name,
      passed,
      seconds: result.seconds,
      ...(result.timedOut ? { timedOut: true as const } : {}),
      ...(failing.length > 0 ? { failingTests: failing } : {}),
      ...(passed ? {} : { tail: clean.split("\n").slice(-TAIL_LINES).join("\n").slice(-TAIL_CHARS) }),
    });
  }
  return { files: files ?? "unknown: every check ran", ran, skipped };
}
