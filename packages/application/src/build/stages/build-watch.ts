// The build watch follows an implementing run's /out while its container runs. The container
// cannot push and the machine reads the ledger only after the run, so a slice that turned
// committed is handed to `onCommitted` as it lands.
import { createHash } from "node:crypto";
import { isPlainRepoPath, GUARD_MAILBOX, guardRequestCanon, GuardRequest, type GuardAnswer, type CheckContext, type DecisionOverrides, type LedgerSlice, Ledger, PACKS, Slice, confidenceOf, CHECKS_DIR, STAGE_FILE, REDIRECT_MAX } from "@hardness/contracts";
import { constants, opendirSync } from "node:fs";
import { copyFile, lstat, mkdir, open, opendir, readFile, realpath, rename, rm, writeFile } from "node:fs/promises";
import { join, sep } from "node:path";
import { type NoProgressStop, type ProgressFact, noProgressStop } from "@hardness/domain/build";
import { workingNow } from "@hardness/domain/build";
import { NOT_TAUTOLOGICAL_PROBLEM, RIGHT_REASON_PROBLEM, SLICE_NOT_TAUTOLOGICAL } from "@hardness/domain/build";

import { plannedMissingModule } from "@hardness/domain/planning";
import { type TruthSink, redCheckTruth } from "@application/agents/decision-truth.ts";
import { type Decide, judgeCheck } from "@application/verify/stages/check-decide.ts";
import type { CardHit } from "@hardness/domain/tasks";
import { looksLikeTestPath, safe } from "@hardness/domain/shared";
import { type AddedLine, type ScopeFacts_from_scope as ScopeFacts, type ScopeLocks, addedLinesOf, assertionsKept, formattingOnly, removedLinesOf, sanitizeFacts, scopeFacts_from_scope as scopeFacts } from "@hardness/domain/build";

/** The most a request file the container writes may hold: a request is a few lines of JSON. */
export const MAX_MAILBOX_BYTES = 64 * 1024;

/**
 * One request file of the mailbox (`checks/<file>` under the run's `/out`), as text: the container writes there and is not trusted.
 * `checks/` must be a real directory (not a link out), the file a regular file of at most 64 KiB, and it is opened with
 * `O_NOFOLLOW | O_NONBLOCK` so a link swapped in after the check, or a FIFO, is refused rather than followed or waited on.
 * Null for anything else, and for a file that is not there yet.
 */
export async function readMailbox(outDir: string, file: string): Promise<string | null> {
  try {
    const dir = join(outDir, CHECKS_DIR);
    if (!(await lstat(dir)).isDirectory()) return null;
    const path = join(dir, file);
    const info = await lstat(path);
    if (!info.isFile() || info.size > MAX_MAILBOX_BYTES) return null;
    const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      // What was opened is what was checked: a file swapped in between the lstat and the open is refused here.
      const opened = await handle.stat();
      if (!opened.isFile() || opened.size > MAX_MAILBOX_BYTES) return null;
      const buffer = Buffer.alloc(MAX_MAILBOX_BYTES + 1);
      const { bytesRead } = await handle.read(buffer, 0, buffer.length, 0);
      return bytesRead > MAX_MAILBOX_BYTES ? null : buffer.subarray(0, bytesRead).toString("utf8");
    } finally {
      await handle.close();
    }
  } catch {
    return null;
  }
}

/** An answer into the mailbox: `checks/` made if missing but never followed if it is a link, the temp file made new (a leftover, or a link the container planted there, removed first) and renamed over the answer. */
export async function writeMailbox(outDir: string, file: string, content: string): Promise<void> {
  const dir = join(outDir, CHECKS_DIR);
  await mkdir(dir, { recursive: true });
  if (!(await lstat(dir)).isDirectory()) throw new Error("checks/ is not a directory");
  // Right before writing: the real path of checks/ is inside the run's folder.
  const [root, real] = await Promise.all([realpath(outDir), realpath(dir)]);
  if (!real.startsWith(root + sep)) throw new Error("checks/ is outside the run folder");
  const tmp = join(dir, `.${file}.tmp`);
  await rm(tmp, { force: true });
  await writeFile(tmp, content, { flag: "wx" });
  await rename(tmp, join(dir, file));
}

/** An answer into a folder of its own, outside `/out`: the guard's answer folder, which the stage container mounts read-only. The folder is made if missing. The temporary file is new, and a rename puts it in place. */
export async function writeAnswerFile(dir: string, file: string, content: string): Promise<void> {
  await mkdir(dir, { recursive: true });
  const tmp = join(dir, `.${file}.tmp`);
  await rm(tmp, { force: true });
  await writeFile(tmp, content, { flag: "wx" });
  await rename(tmp, join(dir, file));
}

/** A file into the mailbox, by its bytes, with the same checks as `writeMailbox` (a real `checks/` inside the run's folder, a new temporary file, a rename over the name): the pick bundle. `from` is the machine's own file. */
export async function writeMailboxFile(outDir: string, file: string, from: string): Promise<void> {
  const dir = join(outDir, CHECKS_DIR);
  await mkdir(dir, { recursive: true });
  if (!(await lstat(dir)).isDirectory()) throw new Error("checks/ is not a directory");
  const [root, real] = await Promise.all([realpath(outDir), realpath(dir)]);
  if (!real.startsWith(root + sep)) throw new Error("checks/ is outside the run folder");
  const tmp = join(dir, `.${file}.tmp`);
  await rm(tmp, { force: true });
  await copyFile(from, tmp, constants.COPYFILE_EXCL);
  await rename(tmp, join(dir, file));
}

export interface BuildWatchOptions {
  /** The run's `/out` folder on the host. */
  outDir: string;
  /** Poll interval in ms. */
  every: number;
  /** Called once per slice that became committed with a commit. */
  onCommitted: (slice: LedgerSlice) => Promise<void>;
  /** Called once per red of a slice that carries a note (a slice that left red and came back is a new red). */
  onRed?: (slice: LedgerSlice) => Promise<void>;
  /** Called once per `checks/scope-request.json` the implementer writes (a rewritten request is a new one). */
  onScopeRequest?: (request: ScopeRequest) => Promise<void>;
  /** Called once per `checks/card-search-request.json` the triage agent writes (a rewritten request is a new one). */
  onCardSearch?: (query: string) => Promise<void>;
  /** Called once per `checks/loop-request-<nonce>-<n>.json` the loop guard writes, in order of first sight and then `n`; its verdict is written as `loop-answer-<nonce>-<n>.json`. A request already there when the watch starts belongs to an earlier container and is never answered. Not awaited by the watch: a judge takes seconds, and a red slice or a commit does not wait for it. */
  onLoopRequest?: (request: LoopRequest) => Promise<LoopVerdict>;
  /** Called once per `checks/mcp-request-<nonce>-<n>.json` a bridged design tool writes (RFC 0013), in order of first sight and then `n`, one at a time; its answer is written as `mcp-answer-<nonce>-<n>.json`. A request already there when the watch starts is never answered. Not awaited by the watch. Past `MAX_MCP_REQUESTS` the watch answers with an error itself and reports the request to `onMcpCapped`. */
  onMcpRequest?: (request: McpRequest) => Promise<McpAnswer>;
  onMcpCapped?: (request: McpRequest) => void;
  /** The coordinator's three calls (RFC 0013, phase 5), each answered through the same queue machinery as the MCP requests: `checks/helper-request-<nonce>-<n>.json` is answered as `helper-answer-<nonce>-<n>.json`, `pick-request-…` as `pick-answer-…` and `pick-ack-…` as `pick-done-…`. Each queue is one at a time, in the order first seen and then by `n`, never awaited by the watch, and capped (`MAX_HELPER_REQUESTS`, `MAX_PICK_REQUESTS`); past its cap the watch answers with an error itself. A request already there when the watch starts is never answered. */
  onHelperRequest?: (request: HelperRequest) => Promise<HelperAnswer>;
  onPickRequest?: (request: PickRequest) => Promise<PickAnswer>;
  onPickAck?: (request: PickAck) => Promise<PickDone>;
  /**
   * The run slot mailbox (RFC 0014): `checks/slot-request-<nonce>-<n>.json` is answered as `slot-answer-<nonce>-<n>.json` once the lease keeper has granted a slot
   * (the handler's promise is the wait), and `slot-release-<nonce>-<n>.json` hands one back. They run on a chain of their own and a faster beat than the rest, so a release is
   * never held behind a grant, a red judged or a slice handed in; each file is removed once read (a run asks often). A request already there when the watch starts is never answered.
   */
  onSlotRequest?: (request: SlotRequest) => Promise<SlotAnswer>;
  onSlotRelease?: (request: SlotRelease) => Promise<void>;
  /**
   * The tool-call guard (RFC 0012). `checks/guard-request-<nonce>-<n>.json` holds a call the factory asks the judge about. Its answer is written as
   * `guard-answer-<nonce>-<n>.json` in `guardAnswers`, a host folder that the container mounts read-only, never in `checks/`. The queue is one at a time,
   * on the fast beat, because a tool call waits. Past `MAX_GUARD_REQUESTS` the watch answers `block` itself. A request that is there at the start is never answered.
   */
  onGuardRequest?: (request: GuardRequest) => Promise<Omit<GuardAnswer, "requestHash">>;
  guardAnswers?: string;
  /** Called once per new `checks/guard-block-<nonce>-<n>.json`, on the fast beat. The notice is a claim of the container: the caller may only make the outcome stricter. */
  onGuardBlock?: (notice: { nonce: string; n: number }) => void;
  log?: (line: string) => void;
  /** Called on the first tick and then at most once per `aliveEvery` ms while the watch runs: the run is working. The interval does not tick while the host sleeps, so the gap before the next call is the sleep (Build's minutes count working time). */
  onAlive?: () => void;
  /** Heartbeat spacing in ms; one minute by default. */
  aliveEvery?: number;
  /** The no-progress stop (RFC 0014): once `minutes` of working time pass with nothing improved, `onStop` is called, once. 0 is off. `clock` is monotonic ms (`workingNow`, which does not run while the host sleeps). */
  noProgress?: { minutes: number; onStop: (stop: NoProgressStop) => void; clock?: () => number };
}

/** What the factory asks before a shell command that tests, builds or installs: the intent it read, for the row. */
export interface SlotRequest {
  nonce: string;
  n: number;
  intent: string;
}
/** The machine's answer: a slot was granted (`waitedMs` is the queue's time, not the run's working time), or the factory runs the command as it would without a slot. */
export type SlotAnswer = { ok: true; waitedMs: number } | { ok: false; reason: string };
/** One use of the lease given back. */
export interface SlotRelease {
  nonce: string;
  n: number;
  /** The request this ends, and whether the factory gave up waiting for it (a grant that came late is then given back). */
  request?: number;
  cancel?: boolean;
  /** How the command that used it went: its line as a hash, and whether it passed. A claim of the container's, used for nothing but the no-progress clock. */
  command?: string;
  ok?: boolean;
}

/** What `slice_delegate` leaves for the machine. */
export interface HelperRequest {
  nonce: string;
  n: number;
  slice: number;
  message: string;
}
/** The machine's answer to it: the factory hands it to the agent as it is. */
export type HelperAnswer = { ok: true; handle: string; branch: string; base: string; locks: string[] } | { ok: false; error: string };

/** What the pick handshake's first step leaves: the implementer's own head, after it bundled its commits. */
export interface PickRequest {
  nonce: string;
  n: number;
  slice: number;
  head: string;
}
/** The pick: `bundle` is a file in `checks/` holding one ref, the picked one, over the implementer's head; `retry` asks the factory to bundle and ask again; `conflict` says the pick conflicted (the `error` has the words the agent sees). */
export type PickAnswer = { ok: true; tip: string; picked: string[]; bundle: string } | { ok: false; retry?: true; conflict?: true; error?: string };

/** The factory's acknowledgement that its own HEAD is now the picked tip. */
export interface PickAck {
  nonce: string;
  n: number;
  slice: number;
  head: string;
}
/** The machine's last word on a pick: whether it moved the card's branch. */
export type PickDone = { ok: boolean; reason?: string };

/** The coordinator the watch calls (slice 77 implements it). */
export interface HelperCoordinator {
  onHelperRequest(request: HelperRequest): Promise<HelperAnswer>;
  onPickRequest(request: PickRequest): Promise<PickAnswer>;
  onPickAck(request: PickAck): Promise<PickDone>;
}

/** What a bridged tool's call leaves for the machine: the number is the file's, the nonce its name's. */
export interface McpRequest {
  nonce: string;
  n: number;
  server: string;
  tool: string;
  args: unknown;
}

/** The answer to an MCP request: the factory returns the file's JSON to the agent as it is. */
export type McpAnswer = { ok: true; text: string; images: string[]; truncated: boolean; imagesDropped?: number } | { ok: false; error: string };

/** What the loop guard's question leaves for the machine: its number is the file's, and the body must say the same. */
export interface LoopRequest {
  n: number;
  digest: string;
}

/** The answer to a loop request: what the guard's `Verdict` reads. */
export interface LoopVerdict {
  stuck: boolean;
  confidence: number;
  cause: string;
  redirect?: string;
}

/** What the implementer's `scope_check` tool leaves for the machine. */
export interface ScopeRequest {
  diffSummary: string;
  outOfMap: { path: string; reason: string }[];
}

export interface BuildWatch {
  /** Stops polling, reads the ledger one last time and waits for the handlers. */
  stop(): Promise<void>;
  /** The ids of the slices already handed to `onCommitted`. */
  seen: ReadonlySet<number>;
  /** One line of the run's transcript: a call that fingerprints an edit or a write (`→ <Tool> <target> ·<fp>`) names a file touched. */
  observe(line: string): void;
  /** A fact about progress from another source (a failing count, a wait for a run slot); the watch stamps it with its clock. */
  fact(fact: DistributiveOmit<ProgressFact, "at">): void;
}

type DistributiveOmit<T, K extends keyof never> = T extends unknown ? Omit<T, K> : never;

/** Reds of one slice judged per run: the first attempt and one rewrite; the rest are the agent's to settle. */
export const MAX_REDS_PER_SLICE = 2;
/** Scope requests judged per run: the first and two fix passes. */
export const MAX_SCOPE_REQUESTS = 3;
/** Board searches answered per run: a triage agent that keeps asking is not helped by more. */
export const MAX_CARD_SEARCHES = 5;
/** Loop requests judged per run: the container writes the files, and each one is a metered decision. */
export const MAX_LOOP_REQUESTS = 20;
/** Design tool calls answered per run: each one is a call to an outside server. */
export const MAX_MCP_REQUESTS = 60;
/** Helper requests answered per run: one helper at a time, and a rerun or two. */
export const MAX_HELPER_REQUESTS = 4;
/** Pick requests (and acknowledgements) answered per run: each slice picks once, a retry or two more. */
export const MAX_PICK_REQUESTS = 12;
/** Guard requests answered by the judge per run. Past it the watch blocks the call itself. */
export const MAX_GUARD_REQUESTS = 12;
/** What the watch says past the cap. The same words as the judge's own decline (`JUDGE_DECLINED`), kept here so the build folder does not import the sandbox folder. */
/** The sha256 (hex) of the request the machine judged. */
const guardRequestHash = (request: GuardRequest): string => createHash("sha256").update(guardRequestCanon(request)).digest("hex");
const GUARD_DECLINED = "the judge declined this call";
/** Slot requests answered per run: an agent tests often. Past it the factory runs commands as today. */
export const MAX_SLOT_REQUESTS = 600;
/** How often the slot mailbox is looked at at most: a release and a grant are not worth waiting out the stage's own beat. */
const SLOT_EVERY_MS = 250;
/** The most names of `checks/` one look reads. */
const MAX_NAMES = 200;
/** Looks at an unreadable request file before it is given up. */
const UNREADABLE_LOOKS = 5;
const LOOP_REQUEST_NAME = /^loop-request-([0-9a-f]{8})-(\d{1,4})\.json$/;
const MCP_REQUEST_NAME = /^mcp-request-([0-9a-f]{8})-(\d{1,4})\.json$/;
const HELPER_REQUEST_NAME = /^helper-request-([0-9a-f]{8})-(\d{1,4})\.json$/;
const PICK_REQUEST_NAME = /^pick-request-([0-9a-f]{8})-(\d{1,4})\.json$/;
const SLOT_REQUEST_NAME = /^slot-request-([0-9a-f]{8})-(\d{1,5})\.json$/;
const SLOT_RELEASE_NAME = /^slot-release-([0-9a-f]{8})-(\d{1,5})\.json$/;
const GUARD_REQUEST_NAME = new RegExp(`^${GUARD_MAILBOX.request}-([0-9a-f]{8})-(\\d{1,10})\\.json$`);
const GUARD_BLOCK_NAME = new RegExp(`^${GUARD_MAILBOX.block}-([0-9a-f]{8})-(\\d{1,4})\\.json$`);
const PICK_ACK_NAME = /^pick-ack-([0-9a-f]{8})-(\d{1,4})\.json$/;
const COMMIT_ID = /^[0-9a-f]{40}$/;
/** The longest message a helper request may carry: what `slice_delegate` accepts. */
const MAX_HELPER_MESSAGE = 2000;

/** The loop request files in a list of names, with the nonce and number their names carry; the order of `n`. */
function loopNames(names: readonly string[], pattern: RegExp = LOOP_REQUEST_NAME): Array<{ name: string; nonce: string; n: number }> {
  return names
    .flatMap((name) => {
      const found = pattern.exec(name);
      return found ? [{ name, nonce: found[1]!, n: Number(found[2]) }] : [];
    })
    .sort((a, b) => a.n - b.n || (a.nonce < b.nonce ? -1 : a.nonce > b.nonce ? 1 : 0));
}

/** At most `MAX_NAMES` names of the run's `checks/` folder; none when it is missing or not a real directory. */
async function checkNames(outDir: string): Promise<string[]> {
  try {
    const dir = join(outDir, CHECKS_DIR);
    if (!(await lstat(dir)).isDirectory()) return [];
    const names: string[] = [];
    const handle = await opendir(dir);
    try {
      for await (const entry of handle) {
        names.push(entry.name);
        if (names.length >= MAX_NAMES) break;
      }
    } finally {
      await handle.close().catch(() => {});
    }
    return names;
  } catch {
    return [];
  }
}

/** The same, once and at once, for the watch's start. */
function checkNamesNow(outDir: string): string[] {
  try {
    const dir = join(outDir, CHECKS_DIR);
    const handle = opendirSync(dir);
    const names: string[] = [];
    try {
      for (let entry = handle.readSync(); entry && names.length < MAX_NAMES; entry = handle.readSync()) names.push(entry.name);
    } finally {
      handle.closeSync();
    }
    return names;
  } catch {
    return [];
  }
}

/** The longest digest a loop request may carry: what `loop_judge` accepts. */
const MAX_LOOP_DIGEST = 6000;
/** The tail of a red note a decision sees: the failing lines are at the end, and a note is agent-written. */
export const NOTE_TAIL = 4096;

export function buildWatch(options: BuildWatchOptions): BuildWatch {
  const seen = new Set<number>();
  const reds = new Set<string>();
  const redsPerSlice = new Map<number, number>();
  let scopeRequests = 0;
  let lastRequest = "";
  let lastSearch = "";
  let cardSearches = 0;
  // The requests of an earlier container are in the folder when the watch starts: they are handled already, and never answered.
  const loopSeen = new Set<string>(options.onLoopRequest ? loopNames(checkNamesNow(options.outDir)).map((r) => r.name) : []);
  const loopQueue: Array<{ name: string; nonce: string; n: number }> = [];
  let loopsHandled = 0;
  let unreadable = 0;
  let loopPending = false;
  let loopCapLogged = false;
  let stopped = false;
  let tick: Promise<void> = Promise.resolve();
  // What the no-progress stop reads (packages/domain/src/build/build-progress.ts): the facts the watch saw, on one monotonic clock.
  const clock = options.noProgress?.clock ?? workingNow;
  const startedAt = clock();
  const facts: ProgressFact[] = [];
  const sliceStatus = new Map<number, string>();
  const sliceCommit = new Map<number, string>();
  let calls = 0;
  let edits = 0;
  let lastCall = "";
  let lastFailing = "";
  let stalled = false;
  const fact = (f: DistributiveOmit<ProgressFact, "at">): void => void facts.push({ ...f, at: clock() } as ProgressFact);
  const observe = (line: string): void => {
    if (!line.startsWith("→ ")) return;
    calls += 1;
    lastCall = line.slice(0, 200).trim();
    const edited = /^→ \S+ (.+?) ·[0-9a-f]+\s*$/i.exec(line);
    if (edited) {
      edits += 1;
      fact({ kind: "files", files: [edited[1]!] });
    }
  };
  const checkStalled = (): void => {
    const limit = options.noProgress;
    if (!limit || stalled || stopped) return;
    const stop = noProgressStop({ since: startedAt, now: clock(), facts, limitMinutes: limit.minutes, doing: lastCall, failing: lastFailing, tried: calls > 0 ? [`${calls} tool calls and ${edits} edits, none of them new progress`] : [] });
    if (!stop) return;
    stalled = true;
    try {
      limit.onStop(stop);
    } catch (error) {
      options.log?.(`build watch: no-progress stop: ${(error as Error).message}`);
    }
  };

  const poll = async (): Promise<void> => {
    let ledger: Ledger;
    try {
      ledger = Ledger.parse(JSON.parse(await readFile(join(options.outDir, STAGE_FILE.ledger), "utf8")));
    } catch {
      return; // not written yet, or half-written: the next tick retries
    }
    for (const slice of ledger.slices) {
      if (stopped) return;
      if (sliceStatus.get(slice.id) !== slice.status) {
        sliceStatus.set(slice.id, slice.status);
        fact({ kind: "slice", id: slice.id, status: slice.status });
      }
      if (slice.commit && sliceCommit.get(slice.id) !== slice.commit) {
        sliceCommit.set(slice.id, slice.commit);
        fact({ kind: "commit", sha: slice.commit });
      }
      if (slice.status === "red" && slice.note) lastFailing = slice.note.split(/\r?\n/, 1)[0]!.trim();
      if (slice.status !== "red") {
        for (const key of [...reds]) if (key.startsWith(`${slice.id}:`)) reds.delete(key);
      } else if (options.onRed && slice.note) {
        const key = `${slice.id}:${slice.note}`;
        if (!reds.has(key) && (redsPerSlice.get(slice.id) ?? 0) < MAX_REDS_PER_SLICE) {
          reds.add(key);
          fact({ kind: "scenario_red", key: `slice ${slice.id}` });
          redsPerSlice.set(slice.id, (redsPerSlice.get(slice.id) ?? 0) + 1);
          try {
            await options.onRed(slice);
          } catch (error) {
            options.log?.(`build watch: red ${slice.id}: ${(error as Error).message}`);
          }
        }
      }
      if (slice.status !== "committed" || !slice.commit || seen.has(slice.id)) continue;
      seen.add(slice.id);
      try {
        await options.onCommitted(slice);
      } catch (error) {
        options.log?.(`build watch: slice ${slice.id}: ${(error as Error).message}`);
      }
    }
  };

  const requests = async (): Promise<void> => {
    if (!options.onScopeRequest) return;
    const text = await readMailbox(options.outDir, "scope-request.json");
    if (text === null) return;
    if (text === lastRequest) return;
    let request: ScopeRequest;
    try {
      const parsed = JSON.parse(text) as Partial<ScopeRequest>;
      request = { diffSummary: String(parsed.diffSummary ?? ""), outOfMap: Array.isArray(parsed.outOfMap) ? parsed.outOfMap : [] };
    } catch {
      return; // half-written: the next tick retries
    }
    lastRequest = text;
    if (scopeRequests >= MAX_SCOPE_REQUESTS) return;
    scopeRequests += 1;
    try {
      await options.onScopeRequest(request);
    } catch (error) {
      options.log?.(`build watch: scope request: ${(error as Error).message}`);
    }
  };

  const searches = async (): Promise<void> => {
    if (!options.onCardSearch) return;
    const text = await readMailbox(options.outDir, "card-search-request.json");
    if (text === null) return;
    if (text === lastSearch) return;
    let query: string;
    try {
      const parsed = JSON.parse(text) as { query?: unknown };
      if (typeof parsed.query !== "string") return;
      query = parsed.query;
    } catch {
      return; // half-written: the next tick retries
    }
    lastSearch = text;
    if (cardSearches >= MAX_CARD_SEARCHES) return;
    cardSearches += 1;
    try {
      await options.onCardSearch(query);
    } catch (error) {
      options.log?.(`build watch: card search: ${(error as Error).message}`);
    }
  };

  /** The loop guard's questions, one judge at a time, in the order they were first seen and then by `n`: a request that arrives while one is pending waits for a later tick. Each is judged off the tick; once the watch stops its answer is dropped, for the run's folder may be gone. At most `MAX_LOOP_REQUESTS` files are handled per watch, and a file that is not JSON, names another nonce or number than its own, or holds an over-long digest is skipped and counts. */
  const loops = async (): Promise<void> => {
    if (!options.onLoopRequest) return;
    for (const request of loopNames(await checkNames(options.outDir))) {
      if (loopSeen.has(request.name)) continue;
      loopSeen.add(request.name);
      loopQueue.push(request);
    }
    while (!loopPending && loopQueue.length > 0) {
      if (loopsHandled >= MAX_LOOP_REQUESTS) {
        if (!loopCapLogged) options.log?.(`build watch: loop request limit (${MAX_LOOP_REQUESTS}) reached; later requests are ignored`);
        loopCapLogged = true;
        loopQueue.length = 0;
        return;
      }
      const { name, nonce, n } = loopQueue[0]!;
      const text = await readMailbox(options.outDir, name);
      // Not readable yet (half-written, or gone): the next tick looks again and it keeps its place. One still unreadable after a few looks (a file over the cap, a link) is skipped and counts.
      if (text === null) {
        unreadable += 1;
        if (unreadable < UNREADABLE_LOOKS) return;
        options.log?.(`build watch: loop request ${nonce}-${n} cannot be read; skipped`);
      }
      unreadable = 0;
      loopQueue.shift();
      if (text === null) {
        loopsHandled += 1;
        continue;
      }
      loopsHandled += 1;
      let digest = "";
      try {
        const parsed = JSON.parse(text) as { nonce?: unknown; n?: unknown; digest?: unknown } | null;
        if (parsed?.nonce !== nonce || parsed?.n !== n) {
          options.log?.(`build watch: loop request ${nonce}-${n} names another nonce or number than its file; skipped`);
          continue;
        }
        if (typeof parsed.digest === "string") digest = parsed.digest;
      } catch {
        options.log?.(`build watch: loop request ${nonce}-${n} is not JSON; skipped`);
        continue;
      }
      if (digest.length > MAX_LOOP_DIGEST) {
        options.log?.(`build watch: loop request ${nonce}-${n} has a digest over ${MAX_LOOP_DIGEST} characters; skipped`);
        continue;
      }
      loopPending = true;
      void options.onLoopRequest({ n, digest }).then(
        async (verdict) => {
          if (!stopped) await writeMailbox(options.outDir, `loop-answer-${nonce}-${n}.json`, JSON.stringify(verdict));
        },
        (error: unknown) => options.log?.(`build watch: loop request ${nonce}-${n}: ${error instanceof Error ? error.message : String(error)}`),
      ).catch(() => {}).finally(() => {
        loopPending = false;
      });
    }
  };

  /** One queue of numbered requests, one at a time, in the order first seen and then by `n`. A file that is not JSON, names another number than its own or fails `parse` is skipped and counts; past `cap` the request gets `capped` as its answer and the handler is not called. Answers are dropped once the watch has stopped. */
  const queued = <R extends { nonce: string; n: number }>(spec: {
    on: boolean;
    label: string;
    pattern: RegExp;
    answer: string;
    cap: number;
    parse: (body: Record<string, unknown>, nonce: string, n: number) => R | null;
    handle: (request: R) => Promise<unknown>;
    capped: (request: R) => unknown;
    /** The request file is removed once read: the mailbox is a bounded list of names, and this kind is asked for often. */
    consume?: boolean;
    /** The folder the answer goes to when it is not this run's `checks/`. */
    answerDir?: string;
  }): (() => Promise<void>) => {
    // The requests of an earlier container are in the folder when the watch starts: they are handled already, and never answered.
    const seenNames = new Set<string>(spec.on ? loopNames(checkNamesNow(options.outDir), spec.pattern).map((r) => r.name) : []);
    const queue: Array<{ name: string; nonce: string; n: number }> = [];
    let handled = 0;
    let unreadableLooks = 0;
    let pending = false;
    return async () => {
      if (!spec.on) return;
      for (const request of loopNames(await checkNames(options.outDir), spec.pattern)) {
        if (seenNames.has(request.name)) continue;
        seenNames.add(request.name);
        queue.push(request);
      }
      while (!pending && queue.length > 0) {
        const { name, nonce, n } = queue[0]!;
        const text = await readMailbox(options.outDir, name);
        if (text === null) {
          unreadableLooks += 1;
          if (unreadableLooks < UNREADABLE_LOOKS) return;
          options.log?.(`build watch: ${spec.label} request ${nonce}-${n} cannot be read; skipped`);
        }
        unreadableLooks = 0;
        queue.shift();
        handled += 1;
        if (text === null) continue;
        if (spec.consume) await rm(join(options.outDir, CHECKS_DIR, name), { force: true }).catch(() => {});
        let request: R | null;
        try {
          const parsed = JSON.parse(text) as Record<string, unknown> | null;
          request = parsed && typeof parsed === "object" && parsed.n === n ? spec.parse(parsed, nonce, n) : null;
        } catch {
          options.log?.(`build watch: ${spec.label} request ${nonce}-${n} is not JSON; skipped`);
          continue;
        }
        if (!request) {
          options.log?.(`build watch: ${spec.label} request ${nonce}-${n} names another number than its file or is malformed; skipped`);
          continue;
        }
        const answerName = `${spec.answer}-${nonce}-${n}.json`;
        const put = (text: string): Promise<void> => (spec.answerDir ? writeAnswerFile(spec.answerDir, answerName, text) : writeMailbox(options.outDir, answerName, text));
        if (handled > spec.cap) {
          if (!stopped) await put(JSON.stringify(spec.capped(request)));
          continue;
        }
        pending = true;
        void spec.handle(request).then(
          async (answer) => {
            if (!stopped) await put(JSON.stringify(answer));
          },
          (error: unknown) => options.log?.(`build watch: ${spec.label} request ${nonce}-${n}: ${error instanceof Error ? error.message : String(error)}`),
        ).catch(() => {}).finally(() => {
          pending = false;
        });
      }
    };
  };

  /** The design tools' calls. */
  const mcps = queued<McpRequest>({
    on: !!options.onMcpRequest,
    label: "mcp",
    pattern: MCP_REQUEST_NAME,
    answer: "mcp-answer",
    cap: MAX_MCP_REQUESTS,
    parse: (body, nonce, n) => (typeof body.server === "string" && typeof body.tool === "string" ? { nonce, n, server: body.server, tool: body.tool, args: body.args } : null),
    handle: (r) => options.onMcpRequest!(r),
    capped: (r) => {
      options.onMcpCapped?.(r);
      const capped: McpAnswer = { ok: false, error: "too many design tool calls in this run" };
      return capped;
    },
  });
  const sliceOf = (body: Record<string, unknown>): number | null => (typeof body.slice === "number" && Number.isInteger(body.slice) && body.slice >= 0 ? body.slice : null);
  /** The ui-designer's requests: the delegation, the pick and its acknowledgement. */
  const helpers = queued<HelperRequest>({
    on: !!options.onHelperRequest,
    label: "helper",
    pattern: HELPER_REQUEST_NAME,
    answer: "helper-answer",
    cap: MAX_HELPER_REQUESTS,
    parse: (body, nonce, n) => {
      const slice = sliceOf(body);
      return slice === null || (body.message !== undefined && typeof body.message !== "string") ? null : { nonce, n, slice, message: String(body.message ?? "").slice(0, MAX_HELPER_MESSAGE) };
    },
    handle: (r) => options.onHelperRequest!(r),
    capped: () => ({ ok: false, error: "too many helper requests in this run" }),
  });
  const headOf = (body: Record<string, unknown>): string | null => (typeof body.head === "string" && COMMIT_ID.test(body.head) ? body.head : null);
  const picks = queued<PickRequest>({
    on: !!options.onPickRequest,
    label: "pick",
    pattern: PICK_REQUEST_NAME,
    answer: "pick-answer",
    cap: MAX_PICK_REQUESTS,
    parse: (body, nonce, n) => {
      const slice = sliceOf(body);
      const head = headOf(body);
      return slice === null || head === null ? null : { nonce, n, slice, head };
    },
    handle: (r) => options.onPickRequest!(r),
    capped: () => ({ ok: false, error: "too many pick requests in this run" }),
  });
  const acks = queued<PickAck>({
    on: !!options.onPickAck,
    label: "pick ack",
    pattern: PICK_ACK_NAME,
    answer: "pick-done",
    cap: MAX_PICK_REQUESTS,
    parse: (body, nonce, n) => {
      const slice = sliceOf(body);
      const head = headOf(body);
      return slice === null || head === null ? null : { nonce, n, slice, head };
    },
    handle: (r) => options.onPickAck!(r),
    capped: () => ({ ok: false, reason: "too many pick acknowledgements in this run" }),
  });

  const hasN = (body: Record<string, unknown>): boolean => typeof body.n === "number";
  /** The run slot mailbox: grants (one at a time, each held until the keeper has a slot) and releases (their own queue, so a release never waits behind a grant). */
  const slotGrants = queued<SlotRequest>({
    on: !!options.onSlotRequest,
    label: "slot",
    pattern: SLOT_REQUEST_NAME,
    answer: "slot-answer",
    cap: MAX_SLOT_REQUESTS,
    consume: true,
    parse: (body, nonce, n) => (hasN(body) && typeof body.intent === "string" ? { nonce, n, intent: body.intent.slice(0, 40) } : null),
    // The minutes a run waits for its slot are not the run's: the no-progress clock leaves them out.
    handle: async (r) => {
      fact({ kind: "slot_waiting" });
      try {
        return await options.onSlotRequest!(r);
      } finally {
        fact({ kind: "slot_granted" });
      }
    },
    capped: () => {
      const refused: SlotAnswer = { ok: false, reason: "too many slot requests in this run" };
      return refused;
    },
  });
  const slotReleases = queued<SlotRelease>({
    on: !!options.onSlotRelease,
    label: "slot release",
    pattern: SLOT_RELEASE_NAME,
    answer: "slot-done",
    cap: MAX_SLOT_REQUESTS,
    consume: true,
    parse: (body, nonce, n) => (hasN(body) ? { nonce, n, ...(typeof body.request === "number" ? { request: body.request } : {}), ...(body.cancel === true ? { cancel: true } : {}), ...(typeof body.command === "string" && /^[0-9a-f]{10}$/.test(body.command) && typeof body.ok === "boolean" ? { command: body.command, ok: body.ok } : {}) } : null),
    handle: async (r) => {
      if (r.command !== undefined && r.ok !== undefined) fact({ kind: "command", command: r.command, ok: r.ok });
      await options.onSlotRelease!(r);
      return { ok: true };
    },
    capped: () => ({ ok: true }),
  });
  /** The tool-call guard's questions: one at a time, with the answer in the read-only folder. Without the folder, nothing is answered. */
  const guardAsks = queued<GuardRequest>({
    on: !!options.onGuardRequest && !!options.guardAnswers,
    label: "guard",
    pattern: GUARD_REQUEST_NAME,
    answer: GUARD_MAILBOX.answer,
    cap: MAX_GUARD_REQUESTS,
    consume: true,
    ...(options.guardAnswers ? { answerDir: options.guardAnswers } : {}),
    parse: (body, nonce, n) => {
      const parsed = GuardRequest.safeParse(body);
      return parsed.success && parsed.data.nonce === nonce && parsed.data.n === n ? parsed.data : null;
    },
    // The answer names the request the machine judged, so the factory takes it only for the body it wrote.
    handle: async (r) => ({ ...(await options.onGuardRequest!(r)), requestHash: guardRequestHash(r) }) satisfies GuardAnswer,
    capped: (r) => ({ verdict: "block", reason: GUARD_DECLINED, requestHash: guardRequestHash(r) }) satisfies GuardAnswer,
  });
  /** The block notices: new names only. A notice from an earlier container is in the folder at the start and is never read. */
  const noticesSeen = new Set<string>(options.onGuardBlock ? loopNames(checkNamesNow(options.outDir), GUARD_BLOCK_NAME).map((r) => r.name) : []);
  const guardNotices = async (): Promise<void> => {
    if (!options.onGuardBlock) return;
    for (const notice of loopNames(await checkNames(options.outDir), GUARD_BLOCK_NAME)) {
      if (noticesSeen.has(notice.name) || stopped) continue;
      noticesSeen.add(notice.name);
      try {
        options.onGuardBlock({ nonce: notice.nonce, n: notice.n });
      } catch (error) {
        options.log?.(`build watch: the guard block handler failed: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
  };
  let slotChain: Promise<void> = Promise.resolve();
  const slotTimer =
    options.onSlotRequest || options.onSlotRelease || options.onGuardRequest || options.onGuardBlock
      ? setInterval(() => {
          slotChain = slotChain.then(() => (stopped ? undefined : guardNotices().then(slotReleases).then(slotGrants).then(guardAsks))).catch(() => {});
        }, Math.min(options.every, SLOT_EVERY_MS))
      : null;

  let lastAlive = Number.NEGATIVE_INFINITY;
  const timer = setInterval(() => {
    if (options.onAlive && !stopped && Date.now() - lastAlive >= (options.aliveEvery ?? 60_000)) {
      lastAlive = Date.now();
      try {
        options.onAlive();
      } catch {
        // a heartbeat that cannot be written never stops the watch
      }
    }
    checkStalled();
    // Notices first: a commit on the same tick as a notice then finds the run already held.
    tick = tick.then(() => (stopped ? undefined : guardNotices().then(poll).then(requests).then(searches).then(loops).then(mcps).then(helpers).then(picks).then(acks)));
  }, options.every);

  return {
    seen,
    observe,
    fact,
    async stop() {
      clearInterval(timer);
      if (slotTimer) clearInterval(slotTimer);
      await tick;
      await slotChain;
      // One last look: a slice committed just before the container exited is still pushed. A notice is read first.
      await guardNotices();
      await poll();
      await requests();
      await searches();
      stopped = true;
    },
  };
}

/** The loop judge's budget for the redirect writer: past it the guard uses its own template. */
export const REDIRECT_BUDGET_MS = 30_000;
const CALM: LoopVerdict = { stuck: false, confidence: 0, cause: "productive" };

export interface LoopAnswersDeps {
  /** The pack the run is: it names itself in the judge's context. */
  pack: string;
  /** Whether the pack may change files: only then does a redirect have anything to steer. */
  writable: boolean;
  repoPath: string | null;
  /** Null when no decision can run. Read at call time. */
  decide: Decide | null;
  overrides: Record<string, DecisionOverrides>;
  redirectMs?: number;
  log?: (line: string) => void;
}

/** The machine's side of the loop guard's question: `loop_judge` over the digest, and for a stuck verdict on a writable pack `loop_redirect`. Any failure is "not stuck" and no redirect. Never throws. */
export function loopAnswers(deps: LoopAnswersDeps) {
  const log = deps.log ?? (() => {});
  const redirectOf = async (loop: { digest: string; pack: string; calls: number; cause: string }): Promise<string | undefined> => {
    if (!deps.decide) return undefined;
    let timer: NodeJS.Timeout | undefined;
    try {
      const answer = await Promise.race([
        deps.decide("loop_redirect", { kind: "loop", loop }, deps.repoPath),
        new Promise<null>((resolve) => (timer = setTimeout(() => resolve(null), deps.redirectMs ?? REDIRECT_BUDGET_MS))),
      ]);
      if (answer === null) {
        log("loop judge: the redirect took too long; the guard's own text goes in");
        return undefined;
      }
      const text = typeof answer.redirect === "string" ? answer.redirect.replace(/\s+/g, " ").trim().slice(0, REDIRECT_MAX) : "";
      return text || undefined;
    } catch (error) {
      log(`loop judge: redirect skipped: ${error instanceof Error ? error.message : String(error)}`);
      return undefined;
    } finally {
      clearTimeout(timer);
    }
  };
  return {
    async onLoopRequest(request: LoopRequest): Promise<LoopVerdict> {
      if (request.digest === "") return CALM;
      // The guard's digest opens with its own counter: the calls the segment has seen.
      const calls = Number(/^turns=(\d+)/.exec(request.digest)?.[1] ?? 0);
      const loop = { digest: request.digest, pack: deps.pack, calls };
      const { answer } = await judgeCheck(deps.decide, "loop_judge", { kind: "loop", loop }, deps.repoPath, deps.overrides, log);
      if (!answer) return CALM;
      try {
        // Stuck is the yes the pack's own bar accepts: the judge's confidence is the yes/no's, the cause only names it.
        const pack = PACKS.loop_judge;
        const bar = deps.overrides.loop_judge?.stuck?.proceed ?? pack.policy.stuck?.proceed ?? 0.7;
        const confidence = confidenceOf(pack.questions.stuck!, answer.stuck);
        const said = (answer.stuck as { value?: unknown } | undefined)?.value === true;
        const choice = (answer.cause as { choice?: unknown } | undefined)?.choice;
        const cause = typeof choice === "string" ? choice : "productive";
        if (!said || !(confidence >= bar)) return { stuck: false, confidence: Number.isFinite(confidence) ? confidence : 0, cause };
        const redirect = deps.writable ? await redirectOf({ ...loop, cause }) : undefined;
        return { stuck: true, confidence, cause, ...(redirect ? { redirect } : {}) };
      } catch (error) {
        log(`loop judge: unreadable answer: ${error instanceof Error ? error.message : String(error)}`);
        return CALM;
      }
    },
  };
}

/** What a check answers: the verdict against the repo's bars, what is wrong whatever the confidence, and the facts. */
export interface CheckAnswer {
  verdict: string;
  problems: string[];
  facts?: ScopeFacts;
}

export type { Decide };

export interface BuildChecksDeps {
  /** Files outside the plan that earlier Build runs of the card declared, in runs the scope check did not fail: still declared in this one. */
  accepted?: string[];
  /** The run's `/out` on the host: answers go to `checks/` beside the requests. */
  outDir: string;
  repoPath: string | null;
  worktree: string;
  /** The commit the change is measured from; null when none can be trusted: the scope facts then cannot be computed and the stage fails closed. */
  inputCommit: string | null;
  /** The plan's slices (the planner's objects, as the approved plan carries them) and the files they and the code map name. */
  slices: unknown[];
  planned: string[];
  /** The commit of the card's last Build run that passed: its scope check passed then, so a file outside the plan that is the same now as it was there is not out of scope (a re-plan's steps name only what is left to do), and a test gone there is not one this plan removed. */
  passedAt?: string;
  /** The last head the card's checks and reviews passed whole (the Evidence Pack's commit: Verify, Evidence and the Ship review): a scenario test as it was
   *  there was not changed by this run, so it is not a weakened test. One removed is never excused; one changed since still counts. */
  vettedAt?: string;
  /** An approved plan exists (the feature route): an empty planned list does not switch the scope check off. */
  planPresent?: boolean;
  /** The tests the tests step committed, by scenario: the scope is measured from that commit, and any change to one of these files is a weakened test. */
  scenarioTests?: { scenario: string; file: string }[];
  /** Every path of the tests commit: none may change without a person. */
  protectedPaths?: string[];
  /** Which of `paths` are the repo's own files (on its default branch). A deleted test only a card's branch had (one the harness wrote, such as a
   *  prose test on a docs card) is neither a removed test nor an undeclared change. Absent, every deleted test counts. */
  repoFiles?: (paths: string[]) => Promise<Set<string>>;
  /** Tests a person unlocked (approved test-change requests, existing tests the approved plan names): changing or removing one is not a
   *  weakened or removed test, and neither is changing a fixture in the folder of an unlocked test. */
  unlocked?: readonly string[];
  /** Source files that hold Rust's inline tests (the tests step took them as test changes): changing one is not a weakened test. */
  inlineTests?: string[];
  /** Null when no decision can run: every check is skipped. Read at call time. */
  decide: Decide | null;
  overrides: Record<string, DecisionOverrides>;
  /** Told, once a slice commits, whether each judged red was a right-reason red (RFC 0005 wave 7). */
  truth?: TruthSink | null;
  taskId?: string;
  /** The other agent's files (RFC 0013, phase 5), read when asked: the delegated slice's touchpoints on the implementer's run, the implementer's on the helper's (`owner: "implementer"`). */
  locks?: () => ScopeLocks | readonly ScopeLocks[];
  /** The shas the machine itself picked onto the branch (its own `build.helper_picked` rows), read when asked so a pick during the run counts. Empty on the helper's run. */
  picked?: () => ReadonlySet<string>;
  git: { nameStatus(from: string, to: string): Promise<string>; diff(from: string, to: string): Promise<string>;
    /** Each commit of `<from>..HEAD` with its files (`git log --format=%H --name-only --no-renames`). Read only while the other side holds files. */
    commitFiles?(from: string, to: string): Promise<{ sha: string; files: string[] }[]> };
  log?: (line: string) => void;
}

const flag = (answer: Record<string, unknown>, question: string): boolean | null => {
  const value = (answer[question] as { value?: boolean } | undefined)?.value;
  return typeof value === "boolean" ? value : null;
};

/** What a red_check answer says is wrong, whatever its confidence: a confident "no" is a finding too. */
function redProblemsOf(answer: Record<string, unknown>): string[] {
  const no = (question: string, problem: string) => (flag(answer, question) === false ? [problem] : []);
  return [
    ...no("right_reason", RIGHT_REASON_PROBLEM),
    ...no("not_tautological", NOT_TAUTOLOGICAL_PROBLEM),
  ];
}

/** What the facts of the diff say is wrong: a pure function of the lists, so no model is asked. Each line names the files and one action. */
function factProblemsOf(facts: ScopeFacts): string[] {
  const named = (items: readonly string[], plainPaths = false): string => items.slice(0, SCOPE_NAMED).map((i) => (plainPaths && !isPlainRepoPath(i) ? "(a path that is not a plain repository path)" : safe(i).slice(0, 160))).join(", ");
  return [
    ...(facts.undeclared.length > 0 ? [`Not in the plan and not declared: ${named(facts.undeclared, true)}. Revert each one, or declare it in outOfMap with its reason.`] : []),
    ...(facts.newDependencies.length > 0 ? [`The change adds a dependency the plan does not name: ${named(facts.newDependencies)}. Remove it, or ask for a decision.`] : []),
    ...(facts.secrets.length > 0 ? [`The change adds something that looks like a secret or personal data: ${named(facts.secrets)}. Remove it.`] : []),
    ...(facts.removedTests.length > 0 ? [`The change removes a test: ${named(facts.removedTests)}. Restore it.`] : []),
    ...(facts.todos.length > 0 ? [`The change leaves a TODO in place of work: ${named(facts.todos)}. Do the work.`] : []),
  ];
}

const SCOPE_NAMED = 10;

const VERDICT_ORDER = ["proceed", "flag", "ask"] as const;

/** red_check over one check context (a slice's red, or a scenario's in Build's tests step): the verdict, and what a no says is wrong whatever the confidence.
 *  A waived question (`right_reason` when the red is a module the plan creates and is not there yet) counts toward neither; the others are judged as ever. */
export async function judgeRedCheck(decide: Decide | null, check: CheckContext, repoPath: string | null, overrides: Record<string, DecisionOverrides>, log: (line: string) => void = () => {}, waive: readonly string[] = []): Promise<CheckAnswer & { recordId?: string; confidence?: number; failsAt?: string }> {
  const { verdict, answer, recordId, verdicts } = await judgeCheck(decide, "red_check", check, repoPath, overrides, log);
  if (!answer) return { verdict: "skipped", problems: [] };
  const kept = Object.fromEntries(Object.entries(answer).filter(([question]) => !waive.includes(question)));
  // `fails_at` has the lowest bar the registry allows: it only adds a problem here, through the map below, never a verdict of its own.
  const failsAt = (answer.fails_at as { choice?: unknown } | undefined)?.choice;
  const at = typeof failsAt === "string" ? failsAt : undefined;
  const problems = redProblemsOf(kept);
  if ((at === "setup_broken" || at === "before_body" || at === "setup_needs_change") && !waive.includes("right_reason") && !problems.includes(RIGHT_REASON_PROBLEM)) problems.push(RIGHT_REASON_PROBLEM);
  const asked = ["right_reason", "not_tautological"].filter((q) => q in kept && PACKS.red_check.questions[q]);
  const confidence = asked.length > 0 ? Math.min(...asked.map((q) => confidenceOf(PACKS.red_check.questions[q]!, kept[q]))) : undefined;
  const overall = waive.length > 0 && verdicts
    ? Object.entries(verdicts).filter(([question]) => !waive.includes(question)).reduce<(typeof VERDICT_ORDER)[number]>((worst, [, v]) => (VERDICT_ORDER.indexOf(v) > VERDICT_ORDER.indexOf(worst) ? v : worst), "proceed")
    : verdict;
  return { verdict: overall === "proceed" && problems.length > 0 ? "flag" : overall, problems, ...(recordId ? { recordId } : {}), ...(confidence !== undefined && Number.isFinite(confidence) ? { confidence } : {}), ...(at ? { failsAt: at } : {}) };
}

/** The machine's side of the mailbox: judges a red slice and a scope request, answers in files the
 *  luna tools wait on, and computes the facts once more over the final diff. */
export function buildChecks(deps: BuildChecksDeps) {
  const log = deps.log ?? (() => {});
  const write = (file: string, answer: CheckAnswer): Promise<void> => writeMailbox(deps.outDir, file, JSON.stringify(answer));
  /** The records of each slice's judged reds, in order: when the slice commits, they say whether the test was rewritten. */
  const redRecords = new Map<number, string[]>();
  let lastRecord: string | undefined;
  const judge = async (check: CheckContext): Promise<CheckAnswer> => {
    const { verdict, answer, recordId } = await judgeCheck(deps.decide, "red_check", check, deps.repoPath, deps.overrides, log);
    lastRecord = recordId;
    if (!answer) return { verdict: "skipped", problems: [] };
    // The implementer's slice has no holdsToday field (it is the tests step's): its red gets its own sentence.
    const problems = redProblemsOf(answer).map((p) => (p === NOT_TAUTOLOGICAL_PROBLEM ? SLICE_NOT_TAUTOLOGICAL : p));
    return { verdict: verdict === "proceed" && problems.length > 0 ? "flag" : verdict, problems };
  };

  const WEAK_REASON_PROBLEM = "A file you declared has a reason that does not justify it. Give each declared file the reason the slice needs it, or revert it.";
  const REFACTOR_PROBLEM = "the change carries an unrelated refactor: code the plan does not touch was renamed, moved or tidied. Revert it.";
  /** The facts answer what they hold; the model is asked only what they cannot: whether a declared reason justifies its file, and whether the change carries an unrelated refactor.
   *  It is not called when neither applies (no changed file). */
  const judgeScope = async (facts: ScopeFacts, declared: { path: string; reason: string }[], diffSummary: string): Promise<CheckAnswer> => {
    const problems = factProblemsOf(facts);
    const asks = { reasons: declared.some((d) => facts.changed.includes(d.path)), refactor: facts.changed.length > 0 };
    const worst = (verdicts: readonly string[]) => verdicts.reduce<(typeof VERDICT_ORDER)[number]>((w, v) => (VERDICT_ORDER.indexOf(v as never) > VERDICT_ORDER.indexOf(w) ? (v as never) : w), "proceed");
    if (!asks.reasons && !asks.refactor) return { verdict: problems.length > 0 ? "flag" : "proceed", problems };
    const { verdict, answer, recordId, verdicts } = await judgeCheck(deps.decide, "scope_check", { kind: "scope", planned: deps.planned, ...facts, declared, diffSummary }, deps.repoPath, deps.overrides, log);
    lastRecord = recordId;
    if (!answer) return { verdict: problems.length > 0 ? "flag" : "skipped", problems };
    const asked = [...(asks.reasons ? ["planned_or_declared"] : []), ...(asks.refactor ? ["unrelated_refactors"] : [])];
    const all = [
      ...problems,
      ...(asks.reasons && flag(answer, "planned_or_declared") === false ? [WEAK_REASON_PROBLEM] : []),
      ...(asks.refactor && flag(answer, "unrelated_refactors") === false ? [REFACTOR_PROBLEM] : []),
    ];
    // A question that does not apply to this diff counts toward neither the problems nor the verdict.
    const overall = verdicts ? worst(Object.entries(verdicts).filter(([question]) => asked.includes(question)).map(([, v]) => v)) : verdict;
    return { verdict: overall === "proceed" && all.length > 0 ? "flag" : overall, problems: all };
  };

  /** The weakened tests this run made: a scenario test (or a tests-commit file) as the vetted head had it is excused, unless it was removed. A vetted commit
   *  that cannot be read excuses nothing. */
  const weakenedSinceVetted = async (vetted: string, weakened: readonly string[], whole: string): Promise<string[]> => {
    const read = await Promise.all([deps.git.nameStatus(vetted, "HEAD"), deps.git.diff(vetted, "HEAD")]).catch(() => null);
    if (!read) return [...weakened];
    const [names, diff] = read;
    const changed = new Set(names.split("\n").flatMap((l) => l.split("\t").slice(1)).filter(Boolean));
    const removed = new Set(whole.split("\n").map((l) => l.split("\t")).filter(([status = ""]) => status.startsWith("D")).map((cols) => cols[1] ?? ""));
    const added = addedLinesOf(diff);
    const gone = removedLinesOf(diff);
    const touched = [...changed];
    const benign = new Set([...formattingOnly(touched, added, gone), ...assertionsKept(touched, added, gone)]);
    const fileOf = (id: string): string[] => (id.startsWith("file:") ? [id.slice(5)] : (deps.scenarioTests ?? []).filter((t) => t.scenario === id).map((t) => t.file));
    return weakened.filter((id) => fileOf(id).some((file) => removed.has(file) || (changed.has(file) && !benign.has(file))) || fileOf(id).length === 0);
  };

  const factsFor = async (declaredNow: { path: string }[]): Promise<ScopeFacts> => {
    // What earlier runs of the card declared stays declared: this run's scope is the card's whole change since its start, not this run's alone.
    const declared = [...declaredNow, ...(deps.accepted ?? []).map((path) => ({ path }))];
    if (deps.inputCommit === null) throw new Error("there is no commit the card's change can be measured from");
    const [nameStatus, diff] = await Promise.all([deps.git.nameStatus(deps.inputCommit, "HEAD"), deps.git.diff(deps.inputCommit, "HEAD")]);
    const addedLines: AddedLine[] = addedLinesOf(diff);
    // A docs-only run protects no scenario test (Build ran no tests step, or unlocked its commit): a test the card's own branch wrote, and the
    // repo's default branch does not have, is the card's to change or delete. Its removal is not a removed test, a lost scenario tag or an
    // undeclared change. A run that protects scenario tests (scenarioTests, protectedPaths) keeps every one of those checks.
    const protects = (deps.scenarioTests?.length ?? 0) > 0 || (deps.protectedPaths?.length ?? 0) > 0;
    const touchedTests = nameStatus.split("\n").map((l) => l.split("\t")).filter(([status = ""]) => /^[DM]/.test(status)).map((cols) => cols[1] ?? "").filter((p) => p && looksLikeTestPath(p));
    const repo = !protects && deps.repoFiles && touchedTests.length ? await deps.repoFiles(touchedTests).catch(() => new Set(touchedTests)) : new Set(touchedTests);
    const harness = new Set(touchedTests.filter((p) => !repo.has(p)));
    const removedLines = removedLinesOf(diff).filter((l) => !harness.has(l.path));
    const held = deps.locks?.();
    const sets: readonly ScopeLocks[] = held === undefined ? [] : "other" in held ? [held] : held;
    const commitFiles = deps.git.commitFiles;
    const from = deps.inputCommit;
    // Each lock is judged against the commits since it began (a helper's, since its base), not the whole change; none is read for a card with no lock.
    const locks = await Promise.all(sets.map(async (l) => (l.other.length > 0 && commitFiles ? { ...l, commits: await commitFiles(l.since ?? from, "HEAD") } : l)));
    // A test a person unlocked is the change's to edit or remove; so is a fixture in the folder of an unlocked test (DISC-53's callOp helper).
    const unlocked = new Set(deps.unlocked ?? []);
    const unlockedDirs = [...unlocked].map((p) => p.slice(0, p.lastIndexOf("/") + 1)).filter(Boolean);
    const isUnlocked = (path: string) => unlocked.has(path) || (/(^|\/)(__fixtures__|fixtures)\//.test(path) && unlockedDirs.some((dir) => path.startsWith(dir)));
    // A scenario test the repo's formatter reflowed says the same as before: it is not weakened (the tests step's file failed Biome).
    const reformatted = formattingOnly([...new Set([...(deps.scenarioTests ?? []).map((t) => t.file), ...(deps.protectedPaths ?? [])])], addedLines, removedLinesOf(diff));
    // A scenario test edited without touching an assertion or a test case (a moved path, a renamed import) checks what it did: no test change is needed,
    // and the scope check names it for the review (`adjusted`).
    const adjusted = assertionsKept([...new Set([...(deps.scenarioTests ?? []).map((t) => t.file), ...(deps.protectedPaths ?? [])])].filter((p) => !isUnlocked(p) && !reformatted.has(p)), addedLines, removedLinesOf(diff));
    const scenarioTests = (deps.scenarioTests ?? []).filter((t) => !isUnlocked(t.file) && !reformatted.has(t.file) && !adjusted.has(t.file));
    const protectedPaths = (deps.protectedPaths ?? []).filter((p) => !isUnlocked(p) && !reformatted.has(p) && !adjusted.has(p));
    const raw = sanitizeFacts(scopeFacts({ nameStatus, addedLines, removedLines, ...(sets.length > 0 ? { locks, picked: deps.picked?.() ?? new Set<string>() } : {}), planned: deps.planned, declared, planPresent: deps.planPresent === true, ...(scenarioTests.length ? { scenarioTests } : {}), ...(protectedPaths.length ? { protectedPaths } : {}), ...(deps.inlineTests?.length ? { inlineTests: deps.inlineTests } : {}) }));
    // Read from the two trees, so it holds whatever merges lie between; a commit that cannot be read excuses nothing.
    const changedSince = deps.passedAt && (raw.undeclared.length || raw.removedTests.length) ? await deps.git.nameStatus(deps.passedAt, "HEAD").then((text) => new Set(text.split("\n").flatMap((l) => l.split("\t").slice(1)).filter(Boolean)), () => null) : null;
    const scoped = changedSince ? { ...raw, undeclared: raw.undeclared.filter((p) => changedSince.has(p)), removedTests: raw.removedTests.filter((p) => changedSince.has(p)) } : raw;
    // Approving a test's change is the declaration: a plan's steps need not name the file as well.
    const unlockedFacts = unlocked.size ? { ...scoped, undeclared: scoped.undeclared.filter((p) => !isUnlocked(p)), removedTests: scoped.removedTests.filter((p) => !isUnlocked(p)) } : scoped;
    const measured = adjusted.size ? { ...unlockedFacts, adjusted: [...adjusted] } : unlockedFacts;
    const facts = deps.vettedAt && measured.weakened.length > 0 ? { ...measured, weakened: await weakenedSinceVetted(deps.vettedAt, measured.weakened, nameStatus) } : measured;
    if (harness.size === 0) return facts;
    return { ...facts, removedTests: facts.removedTests.filter((p) => !harness.has(p)), undeclared: facts.undeclared.filter((p) => !harness.has(p)) };
  };

  /** The files the implementer declared to scope_check, kept here as the verdict is: the machine took them when they were made, so a final answer that leaves them out does not turn them into undeclared files. */
  let toolDeclared: { path: string; reason: string }[] = [];
  /** The verdict the last scope_check came to, kept here: the answer file lives under /out, which the container can rewrite. */
  let verdict = "skipped";
  /** What the last scope_check's answers found beyond the facts: `unrelated_refactor`. */
  let judgedKinds: string[] = [];

  return {
    async onRed(slice: LedgerSlice): Promise<void> {
      const planned = Slice.safeParse(deps.slices[slice.id - 1]);
      const output = (slice.note ?? "").slice(-NOTE_TAIL);
      const check: CheckContext = { kind: "red", slice: { id: slice.id, title: slice.title, acceptance: planned.success ? planned.data.acceptance : [] }, output };
      // The tests step waives right_reason when the red is a module the plan creates (red_check reads an import error as a wrong reason); so does a slice's red.
      const touchpoints = deps.slices.flatMap((s) => { const one = Slice.safeParse(s); return one.success ? one.data.touchpoints : []; });
      const waived = plannedMissingModule(output, touchpoints) !== null;
      let answer: CheckAnswer;
      if (waived) {
        const judged = await judgeRedCheck(deps.decide, check, deps.repoPath, deps.overrides, log, ["right_reason"]);
        lastRecord = judged.recordId;
        answer = { verdict: judged.verdict, problems: judged.problems.map((p) => (p === NOT_TAUTOLOGICAL_PROBLEM ? SLICE_NOT_TAUTOLOGICAL : p)) };
      } else {
        answer = await judge(check);
      }
      if (lastRecord) redRecords.set(slice.id, [...(redRecords.get(slice.id) ?? []), lastRecord]);
      await write(`red-${slice.id}.json`, answer);
    },
    /** The slice went green: a red the agent got past by rewriting the test (a later red followed it) was not a right-reason red; the last one was. */
    async onGreen(slice: LedgerSlice): Promise<void> {
      const records = redRecords.get(slice.id) ?? [];
      redRecords.delete(slice.id);
      for (const [at, recordId] of records.entries()) {
        await deps.truth?.learned({ pack: "red_check", recordId, label: redCheckTruth(at < records.length - 1), kind: "fact", source: "slice_green", ...(deps.taskId ? { taskId: deps.taskId } : {}) });
      }
    },
    async onScopeRequest(request: ScopeRequest): Promise<void> {
      toolDeclared = request.outOfMap.filter((f) => typeof f?.path === "string");
      let facts: ScopeFacts | null = null;
      try {
        facts = await factsFor(request.outOfMap);
      } catch (error) {
        log(`build checks: scope facts unavailable: ${(error as Error).message}`);
      }
      const answer = facts ? await judgeScope(facts, request.outOfMap, request.diffSummary) : { verdict: "skipped", problems: [] };
      // A locked file is a fact of the diff, not a judgement: it flags whatever the decision said.
      if (facts && facts.lockedTouched.length > 0) {
        answer.problems = [...facts.lockedTouched.map((l) => l.owner === "writer" ? `${l.path}: another writer holds this file. Revert your change to it.` : `${l.path}: held by ${l.owner === "implementer" ? "the implementer" : "the ui-designer"}; revert your change to it`), ...answer.problems];
        answer.verdict = "flag";
      }
      verdict = answer.verdict;
      judgedKinds = answer.problems.some((p) => p.includes("unrelated refactor")) ? ["unrelated_refactor"] : [];
      await write("scope.json", { ...answer, ...(facts ? { facts } : {}) });
    },
    /** The authoritative facts, over the final diff, with the files the answer declared. */
    finalFacts: (declared: { path: string }[]) => factsFor([...declared, ...toolDeclared]),
    /** What the last scope_check's answers found beyond the facts, for the issues' severities. */
    async lastJudged(): Promise<string[]> {
      return judgedKinds;
    },
    /** The verdict the last scope_check came to, or "skipped" when the implementer never asked. */
    async lastVerdict(): Promise<string> {
      return verdict;
    },
  };
}

/** The machine's side of `card_search`: runs the search over the board and answers in the mailbox. The container can ask
 *  only for its own repository's cards: the repo comes from the task, never from the request. */
export function cardSearchAnswers(deps: { outDir: string; search: (query: string) => Promise<CardHit[]> }) {
  return {
    async onCardSearch(query: string): Promise<void> {
      const cards = await deps.search(query);
      await writeMailbox(deps.outDir, "card-search.json", JSON.stringify({ verdict: "ok", problems: [], cards }));
    },
  };
}
