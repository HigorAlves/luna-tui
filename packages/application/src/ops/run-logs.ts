// Run logs over HTTP (RFC 0015): the log of a stage run and of each sub-run it started, live and finished,
// as numbered lines. A run that ended is read from the file kept when its container went; one that runs
// is followed from its container, only while someone reads. A line keeps its number from one to the other:
// both are docker's own order, and a run whose container was found again after a restart is read from that
// container's start. Every line is redacted with the machine's secrets, the repository's and the run's own
// before it leaves.
import { appendFile, lstat, readdir, realpath } from "node:fs/promises";
import { join } from "node:path";

import type { FsPort } from "@application/shared/ports/fs.ts";
import type { StageRunRow } from "@hardness/domain/tasks";
import { type LogLine, LineSplitter, logRedactor, parseStamped, shown } from "@hardness/domain/ops";

/** The kept lines of a run's containers, one JSON object each, in order. Beside `transcript.log`, which keeps its shape. */
export const RUN_LOG_FILE = "run-log.jsonl";
/** What a folder has instead when it is from before, or its stage is host-only. */
const PLAIN_FILES = ["transcript.log", "checks.log"] as const;
export const PAGE_LINES = 1000;
const PAGE_BYTES = 4 * 1024 * 1024;
const POLL_MS = 1000;
/** The longest text a kept line has; redacted whole before it is cut. */
const KEPT_TEXT_CAP = 1024 * 1024;
const KEPT_LINE_CAP = 8 * 1024 * 1024;

/** A container's output, line by line, whole lines only. Ending the iteration, or the signal, ends the read; a container that is gone has no lines. */
export interface ContainerLogs {
  read(container: string, options: { follow: boolean; signal: AbortSignal }): AsyncIterable<{ at: string; text: string }>;
}
export const noContainerLogs = (): ContainerLogs => ({ async *read() {} });

interface LiveRun {
  container: string;
  redact: (text: string) => string;
  /** Its lines are being moved to the file: it is not followed any more. */
  kept: boolean;
}

/** The runs whose container this machine is waiting on, by run folder. A container nobody here waits on (another machine's, one a restart left) is never followed: what to clean its output of is not known. */
export class LiveRuns {
  private readonly runs = new Map<string, LiveRun>();

  start(runDir: string, run: Pick<LiveRun, "container" | "redact">): { keeping(): void; end(): void } {
    const entry: LiveRun = { ...run, kept: false };
    this.runs.set(runDir, entry);
    return {
      keeping: () => void (entry.kept = true),
      end: () => {
        if (this.runs.get(runDir) === entry) this.runs.delete(runDir);
      },
    };
  }

  get(runDir: string): LiveRun | null {
    return this.runs.get(runDir) ?? null;
  }
}

/** Moves a container's ordered log (`docker logs --timestamps`, both streams) to the run's file, after what earlier containers of the run left. */
export async function keepRunLog(runDir: string, ordered: string, redact: (text: string) => string): Promise<void> {
  const lines = ordered.split("\n").flatMap((raw) => {
    const line = parseStamped(raw.replace(/\r$/, ""));
    return line ? [`${JSON.stringify({ at: line.at, text: redact(line.text).slice(0, KEPT_TEXT_CAP) })}\n`] : [];
  });
  if (lines.length > 0) await appendFile(join(runDir, RUN_LOG_FILE), lines.join(""), { mode: 0o600 });
}

export class NoLogError extends Error {
  constructor(what: string) {
    super(what);
    this.name = "NoLogError";
  }
}

/** One log of a run: its own (`main`), the host's checks (`checks`), or a sub-run's, by its suffix. */
export interface RunLogInfo {
  log: string;
  /** Its container is running now. */
  live: boolean;
}

export interface RunLogsDeps {
  stateDir: string;
  fs: Pick<FsPort, "openRegular">;
  /** The task's runs, and its repository; rejects for a task that is not there. */
  runsOf(taskId: string): Promise<StageRunRow[]>;
  repoOf(taskId: string): Promise<string | null>;
  live: Pick<LiveRuns, "get">;
  containers: ContainerLogs;
  /** The machine's own secrets, read at each request: a new credential is redacted at once. */
  machineSecrets(): Record<string, string>;
  /** Every secret the owner keeps for the repository. */
  repoSecrets(repoPath: string): Promise<Record<string, string>>;
  /** How often a run that has nothing to follow yet is looked at again. */
  pollMs?: number;
}

interface Opened {
  taskId: string;
  runId: string;
  log: string;
  dir: string;
  redact: (text: string) => string;
}

const MAIN = "main";
const CHECKS = "checks";

export class RunLogs {
  constructor(private readonly deps: RunLogsDeps) {}

  /** The run's logs: its own first, then the host's checks, then its sub-runs by name. */
  async list(taskId: string, runId: string): Promise<RunLogInfo[]> {
    await this.run(taskId, runId);
    const subs = await this.subRuns(runId);
    const checks = (await this.isFile(join(this.dirOf(runId), "checks.log"))) ? [{ log: CHECKS, live: false }] : [];
    return [{ log: MAIN, live: this.isLive(this.dirOf(runId)) }, ...checks, ...subs.map((log) => ({ log, live: this.isLive(this.dirOf(`${runId}-${log}`)) }))];
  }

  /** The lines from number `from`, at most `limit`. `next` is where to read on; null at the end of a log that ended. */
  async page(taskId: string, runId: string, options: { log?: string; from?: number; limit?: number; signal?: AbortSignal } = {}): Promise<{ lines: LogLine[]; next: number | null }> {
    const opened = await this.open(taskId, runId, options.log);
    const from = Math.max(1, options.from ?? 1);
    const limit = Math.min(Math.max(1, options.limit ?? PAGE_LINES), PAGE_LINES);
    const lines: LogLine[] = [];
    let bytes = 0;
    // Read first: a log that ends while it is read says so on the next page, never before its last lines.
    const ended = await this.ended(opened);
    const stop = new AbortController();
    const signal = options.signal ? AbortSignal.any([stop.signal, options.signal]) : stop.signal;
    for await (const line of this.known(opened, from, signal, false)) {
      lines.push(line);
      bytes += line.text.length;
      if (lines.length >= limit || bytes >= PAGE_BYTES) break;
    }
    stop.abort();
    const full = lines.length >= limit || bytes >= PAGE_BYTES;
    const last = lines.at(-1)?.n ?? from - 1;
    return { lines, next: ended && !full ? null : last + 1 };
  }

  /** Every line after number `after` until the log ends or the signal does. Opened before the first line is asked for, so a log that is not there refuses at once. */
  async follow(taskId: string, runId: string, options: { log?: string; after?: number; signal: AbortSignal }): Promise<AsyncIterable<LogLine>> {
    const opened = await this.open(taskId, runId, options.log);
    return this.lines(opened, (options.after ?? 0) + 1, options.signal);
  }

  private async *lines(opened: Opened, from: number, signal: AbortSignal): AsyncGenerator<LogLine> {
    let next = from;
    let seen: number | null = null;
    while (!signal.aborted) {
      const ended = await this.ended(opened);
      const size = await this.sizeOf(opened);
      // Nothing to follow and nothing new in the file: a long stage with no container is not read again at each look.
      if (!ended && !this.isLive(opened.dir) && seen !== null && size === seen) {
        await wait(this.deps.pollMs ?? POLL_MS, signal);
        continue;
      }
      seen = size;
      for await (const line of this.known(opened, next, signal, true)) {
        next = line.n + 1;
        yield line;
        if (signal.aborted) return;
      }
      if (ended) return;
      await wait(this.deps.pollMs ?? POLL_MS, signal);
    }
  }

  /** What is in the file from number `from`, then what its container wrote since, under the numbers that follow. */
  private async *known(opened: Opened, from: number, signal: AbortSignal, follow: boolean): AsyncGenerator<LogLine> {
    const live = this.deps.live.get(opened.dir);
    let count = 0;
    for await (const line of this.kept(opened)) {
      if (signal.aborted) return;
      count++;
      if (count >= from) yield { n: count, at: line.at, text: shown(line.text, opened.redact) };
    }
    // Its lines went to the file while it was read, or it is another container's turn: the next look reads on.
    if (!live || live.kept || this.deps.live.get(opened.dir) !== live || opened.log === CHECKS) return;
    const redact = (text: string) => opened.redact(live.redact(text));
    for await (const line of this.deps.containers.read(live.container, { follow, signal })) {
      count++;
      if (count >= from) yield { n: count, at: line.at, text: shown(line.text, redact) };
    }
  }

  private async *kept(opened: Opened): AsyncGenerator<{ at: string | null; text: string }> {
    if (opened.log !== CHECKS && (await this.isFile(join(opened.dir, RUN_LOG_FILE)))) {
      for await (const raw of readLines(this.deps.fs, join(opened.dir, RUN_LOG_FILE), { partial: false })) {
        const line = parsed(raw);
        yield line ?? { at: null, text: "" };
      }
      return;
    }
    // A run whose container is being waited on has no plain file of its own yet: one there is another attempt's.
    if (this.deps.live.get(opened.dir)) return;
    for (const name of opened.log === CHECKS ? (["checks.log"] as const) : PLAIN_FILES) {
      const path = join(opened.dir, name);
      if (!(await this.isFile(path))) continue;
      for await (const text of readLines(this.deps.fs, path, { partial: true })) yield { at: null, text };
      return;
    }
  }

  /** Whether nothing more will be written to this log. */
  private async ended(opened: Opened): Promise<boolean> {
    const run = await this.run(opened.taskId, opened.runId).catch(() => null);
    if (!run || run.status !== "running") return true;
    if (opened.log === MAIN || this.isLive(opened.dir)) return false;
    return (await this.isFile(join(opened.dir, opened.log === CHECKS ? "checks.log" : RUN_LOG_FILE))) && this.deps.live.get(opened.dir) === null;
  }

  private async open(taskId: string, runId: string, log: string = MAIN): Promise<Opened> {
    const run = await this.run(taskId, runId);
    // A sub-run is one of the folders that are there, never a path made of what was asked.
    const known = log === MAIN || log === CHECKS || (await this.subRuns(runId)).includes(log);
    if (!known) throw new NoLogError(`run ${runId} has no log of that name`);
    const dir = this.dirOf(log === MAIN || log === CHECKS ? runId : `${runId}-${log}`);
    const repo = await this.deps.repoOf(taskId);
    const redact = logRedactor([this.deps.machineSecrets(), repo ? await this.deps.repoSecrets(repo) : {}]);
    const opened = { taskId, runId, log, dir, redact };
    const files = log === CHECKS ? ["checks.log"] : [RUN_LOG_FILE, ...PLAIN_FILES];
    const some = (await Promise.all(files.map((name) => this.isFile(join(dir, name))))).some(Boolean);
    if (!some && run.status !== "running") throw new NoLogError(`run ${runId} kept no log`);
    return opened;
  }

  private async run(taskId: string, runId: string): Promise<StageRunRow> {
    const run = (await this.deps.runsOf(taskId)).find((r) => r.id === runId);
    if (!run) throw new NoLogError(`task ${taskId} has no run ${runId}`);
    return run;
  }

  /** The run's sub-runs: the folders named `<runId>-<suffix>` that hold a log or have a container now. */
  private async subRuns(runId: string): Promise<string[]> {
    const names = await readdir(join(this.deps.stateDir, "runs"), { withFileTypes: true }).catch(() => []);
    const found: string[] = [];
    for (const entry of names) {
      if (!entry.isDirectory() || !entry.name.startsWith(`${runId}-`)) continue;
      const dir = this.dirOf(entry.name);
      if (this.isLive(dir) || (await this.isFile(join(dir, RUN_LOG_FILE))) || (await this.isFile(join(dir, "transcript.log")))) found.push(entry.name.slice(runId.length + 1));
    }
    return found.sort();
  }

  private async sizeOf(opened: Opened): Promise<number> {
    const sizes = await Promise.all([RUN_LOG_FILE, ...PLAIN_FILES].map((name) => lstat(join(opened.dir, name)).then((info) => info.size, () => 0)));
    return sizes.reduce((sum, size) => sum + size, 0);
  }

  private isLive(dir: string): boolean {
    const live = this.deps.live.get(dir);
    return live !== null && !live.kept;
  }

  private dirOf(name: string): string {
    return join(this.deps.stateDir, "runs", name);
  }

  /** A regular file in a folder that is itself no link: what the machine wrote, where it wrote it. */
  private async isFile(path: string): Promise<boolean> {
    const dir = join(path, "..");
    const [real, runs, info] = await Promise.all([realpath(dir).catch(() => null), realpath(join(this.deps.stateDir, "runs")).catch(() => null), lstat(path).catch(() => null)]);
    return real !== null && runs !== null && real === join(runs, dir.slice(dir.lastIndexOf("/") + 1)) && info !== null && info.isFile();
  }
}

function parsed(raw: string): { at: string | null; text: string } | null {
  try {
    const line = JSON.parse(raw) as { at?: unknown; text?: unknown };
    return typeof line.text === "string" ? { at: typeof line.at === "string" ? line.at : null, text: line.text } : null;
  } catch {
    return null;
  }
}

/** A file's lines through the open file, never a link. With `partial`, what follows the last newline is a line too. */
async function* readLines(fs: Pick<FsPort, "openRegular">, path: string, { partial }: { partial: boolean }): AsyncGenerator<string> {
  let handle;
  try {
    ({ handle } = await fs.openRegular(path));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return;
    throw error;
  }
  try {
    const splitter = new LineSplitter(KEPT_LINE_CAP);
    for await (const chunk of handle.createReadStream({ autoClose: false, start: 0 })) yield* splitter.push(chunk as Buffer);
    const rest = partial ? splitter.rest() : "";
    if (rest !== "") yield rest;
  } finally {
    await handle.close();
  }
}

function wait(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    if (signal.aborted) return resolve();
    const timer = setTimeout(done, ms);
    function done() {
      clearTimeout(timer);
      signal.removeEventListener("abort", done);
      resolve();
    }
    signal.addEventListener("abort", done, { once: true });
  });
}
