// The telemetry port: what the machine says about each run to an observability backend, as typed
// calls. The Laminar adapter (adapters/laminar/) implements it; without a key the no-op below
// answers everything. Nothing here names a backend, and a stage container never sees one: the
// host knows every fact a span needs (the run row, the result, the transcript on disk).
import type { EngineId, PackId, RunInfo, TaskState, TokensIn } from "@hardness/contracts";

/** `MACHINE_TRACES`: nothing, the facts of each run, or the facts and the transcript. */
export type TracesMode = "off" | "metadata" | "host" | "full";

/** What is known about a run as it starts. */
export interface RunStart {
  /** A pipeline stage, a `POST /runs` call, or one replay-eval case. */
  kind: "stage" | "pack" | "eval";
  /** Null for a host-only stage (delivering, shipping). */
  pack: PackId | null;
  /** Null until the runner says which engine it started on (a stage's `started`). */
  engine: EngineId | null;
  /** Groups traces: the task id for its stage runs, the eval run's stamp for its cases. */
  sessionId?: string;
  taskId?: string;
  stage?: TaskState;
  attempt?: number;
  /** A pack run's caller (`X-Luna-Client`), or `eval`. */
  client?: string | null;
}

/** What a run came to. Never the answer nor a client's context: a summary at most (bar `input`/`output` below). */
export interface RunEnd {
  outcome: string;
  /** The run row's status (`passed`, `failed`, `paused`, `aborted`), when there is one. */
  status?: string;
  engine?: EngineId | null;
  error?: string | null;
  summary?: string | null;
  repo?: string | null;
  model?: string | null;
  turns?: number | null;
  costUsd?: number | null;
  /** The runtime's own token count, when the run reported one. */
  tokens?: TokensIn | null;
  durationMs?: number | null;
  /** The result's `run`: runtime, pinned model, SDK version, fingerprint (RFC 0003 §7). */
  info?: RunInfo | null;
  /** A decision pack call's context, and its answer with the verdicts: set only for the pipeline's own
   *  calls (never an HTTP client's), and put on the span only in `full` mode. */
  input?: Record<string, unknown>;
  output?: Record<string, unknown>;
  /** The transcript on the host. Read, and only in `full` mode, by the adapter; never by callers. */
  transcriptPath?: string | null;
  /** What the adapter passes the transcript through before it leaves the machine: the machine's secret values, the token shapes and the personal-data masking. */
  scrub?: (text: string) => string;
}

export interface RunSpan {
  /** Something that happened mid-run: an engine fallback, the container starting, a usage limit, an escalation. */
  event(name: string, payload?: Record<string, unknown>): void;
  /** The backend's trace id for this run, once started; null when nothing is traced. */
  traceId(): string | null;
  /** This run reads Slack text (a conversation's, or a card's that came from Slack): from here on the span carries ids and lengths, never text, and no
   *  container is handed it, unless the person opted in (`MACHINE_TRACES_SLACK_TEXT=on`). Called before `childEnv` and `end`. */
  holdsSlackText(): void;
  /** What a child process (the stage container) needs in its environment to continue this run's
   *  trace: the backend's address and key and the serialized parent span. Empty when nothing is traced. */
  childEnv(): Record<string, string>;
  /** Ends the span. Resolves once the backend has what it needs from disk (the transcript), so a
   *  caller may remove the run folder after awaiting it. Never rejects. */
  end(result: RunEnd): Promise<void>;
}

export interface EvaluationStart {
  name: string;
  /** Evaluations in one group compare in the UI: the pack. */
  groupName: string;
  metadata?: Record<string, unknown>;
}

/** One graded case of a replay eval. */
export interface EvaluationCase {
  id: string;
  index: number;
  /** What the case gave the pack (scrubbed, committed in evals/). */
  data: Record<string, unknown>;
  /** What a good answer must satisfy: the outcome, the checks, the rubric. */
  target?: Record<string, unknown>;
  /** The answer and how it graded. */
  output?: unknown;
  /** Each a number or null; `pass` is 1 or 0. */
  scores: Record<string, number | null>;
  /** The trace the case's run left (`RunSpan.traceId()`), or null. */
  traceId: string | null;
}

export interface Evaluation {
  /** The backend's id for it, or null when nothing is recorded. */
  readonly id: string | null;
  record(evalCase: EvaluationCase): Promise<void>;
  /** Flushes what is buffered. Never rejects. */
  finish(): Promise<void>;
}

/** One example of a dataset: what a pack is given (`data`), what a good answer is (`target`), where it came from (`metadata`). */
export interface Datapoint {
  /** The backend's id, when it has one (a pulled datapoint). */
  id?: string;
  /** Aligns the same case across runs and datasets. */
  taskId: string;
  data: Record<string, unknown>;
  target?: Record<string, unknown>;
  metadata?: Record<string, unknown>;
}

/** An item for a person to label; `idempotencyKey` makes a re-push of the same one a no-op. */
export interface QueueItem {
  idempotencyKey: string;
  data: Record<string, unknown>;
  /** Prefilled with the model's own answer, so the person corrects rather than types. */
  target?: Record<string, unknown>;
  metadata?: Record<string, unknown>;
}

/** Datasets mirroring the repo's cases, and the labeling queue for the ones nobody has labelled. Explicit calls only: nothing pushes by itself. */
export interface Datasets {
  push(name: string, datapoints: Datapoint[]): Promise<{ pushed: number }>;
  pull(name: string, options?: { limit?: number }): Promise<Datapoint[]>;
}
export interface LabelingQueue {
  push(name: string, items: QueueItem[]): Promise<{ pushed: number }>;
}

/** Whether runs are being traced right now, and why not when they are not: what `GET /health` shows. */
export interface TracingStatus {
  on: boolean;
  /** What `MACHINE_TRACES` asks for; `off` when tracing is not configured at all. */
  mode: TracesMode;
  reason: string | null;
  /** When the backend was last looked at (ISO time); null when it never was. */
  checkedAt: string | null;
}

export interface Telemetry {
  readonly mode: TracesMode;
  /** Absent on a telemetry that cannot go on or off by itself: read it with `tracingOf`. */
  tracing?(): TracingStatus;
  readonly datasets: Datasets;
  readonly queue: LabelingQueue;
  run(start: RunStart): RunSpan;
  evaluation(start: EvaluationStart): Promise<Evaluation>;
  /** Sends what is buffered; on shutdown. Never rejects. */
  flush(): Promise<void>;
}

const NO_SPAN: RunSpan = { event: () => {}, holdsSlackText: () => {}, traceId: () => null, childEnv: () => ({}), end: () => Promise.resolve() };
const NO_EVALUATION: Evaluation = { id: null, record: () => Promise.resolve(), finish: () => Promise.resolve() };

/** The telemetry of a machine with no backend configured: every call answers, nothing is kept. */
export function noTelemetry(reason = "no trace key"): Telemetry {
  return {
    mode: "off",
    tracing: () => ({ on: false, mode: "off", reason, checkedAt: null }),
    datasets: { push: () => Promise.resolve({ pushed: 0 }), pull: () => Promise.resolve([]) },
    queue: { push: () => Promise.resolve({ pushed: 0 }) },
    run: () => NO_SPAN,
    evaluation: () => Promise.resolve(NO_EVALUATION),
    flush: () => Promise.resolve(),
  };
}

/** What `telemetry` is doing, whichever kind it is. */
export function tracingOf(telemetry: Telemetry): TracingStatus {
  return telemetry.tracing?.() ?? { on: telemetry.mode !== "off", mode: telemetry.mode, reason: null, checkedAt: null };
}

/** The result of one look at the collector: it answers, or `address` (host:port) is the one that does not. */
export type Reach = { ok: true } | { ok: false; address: string };

export interface WatchOptions {
  /** What `MACHINE_TRACES` asks for. */
  mode: Exclude<TracesMode, "off">;
  /** Where the collector is, as the machine reaches it: said when tracing turns on. */
  address: string;
  /** How a person starts the collector: said when tracing turns off because it does not answer. */
  hint?: string;
  /** The least time between two looks at the collector. */
  intervalMs: number;
  /** A look that takes longer than this counts as the collector not answering. */
  probeTimeoutMs: number;
  /** One look at the collector. */
  reachable(): Promise<Reach>;
  /** Makes the backend; called once it first answers, and again only after it failed to open. */
  open(): Promise<Telemetry>;
  now?: () => number;
  /** One line per change of state; never one per run. */
  log?: (line: string) => void;
  /** Also look on a timer (unref'd), so the state is right when no run starts. The machine sets it; tests do not. */
  timer?: boolean;
}

export interface WatchedTelemetry extends Telemetry {
  tracing(): TracingStatus;
  /** The first look, awaited: the state at boot is known when this resolves. */
  start(): Promise<void>;
  /** Resolves when the look in progress, if any, is over. For tests and shutdown. */
  settled(): Promise<void>;
}

/**
 * A Telemetry that finds its backend by itself. It looks at the collector at boot and then at most once per
 * `intervalMs`, started by a run beginning (or the timer), never waited for: a run uses the answer of the last look,
 * so a collector that is down, hangs or throws costs a run nothing, and tracing turns on from the run after
 * the one that found the collector up. The backend is opened once and reused when the collector goes away and comes back.
 */
export function watchTelemetry(options: WatchOptions): WatchedTelemetry {
  const now = options.now ?? Date.now;
  const log = options.log ?? ((line: string) => console.log(line));
  let backend: Telemetry | null = null;
  let on = false;
  let reason: string | null = null;
  let announced: string | null = null;
  let lastLook: number | null = null;
  let inFlight: Promise<void> | null = null;

  const set = (nowOn: boolean, why: string | null, line: string): void => {
    on = nowOn;
    reason = why;
    if (announced !== line) log(line);
    announced = line;
  };

  const withTimeout = async <T>(work: Promise<T>): Promise<T> => {
    let timer: NodeJS.Timeout | undefined;
    const late = new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error(`the look took longer than ${options.probeTimeoutMs} ms`)), options.probeTimeoutMs);
    });
    try {
      return await Promise.race([work, late]);
    } finally {
      clearTimeout(timer);
    }
  };

  const look = async (): Promise<void> => {
    let reach: Reach;
    try {
      reach = await withTimeout(options.reachable());
    } catch (error) {
      const why = `the collector could not be reached: ${error instanceof Error ? error.message : String(error)}`;
      return set(false, why, `traces off: ${why}`);
    }
    if (!reach.ok) {
      const why = `the collector at ${reach.address} does not answer`;
      return set(false, why, `traces off: ${why}${options.hint ? ` (${options.hint})` : ""}`);
    }
    if (!backend) {
      try {
        backend = await options.open();
      } catch (error) {
        const why = `the trace backend did not start: ${error instanceof Error ? error.message : String(error)}`;
        return set(false, why, `traces off: ${why}`);
      }
    }
    set(true, null, `traces on (${options.mode}) · Laminar at ${options.address}`);
  };

  const lookIfDue = (): void => {
    if (inFlight || (lastLook !== null && now() - lastLook < options.intervalMs)) return;
    lastLook = now();
    inFlight = look()
      .catch(() => {})
      .finally(() => {
        inFlight = null;
      });
  };

  if (options.timer) setInterval(lookIfDue, options.intervalMs).unref();

  const none = noTelemetry();
  const active = (): Telemetry => (on && backend ? backend : none);
  return {
    get mode(): TracesMode {
      return on && backend ? backend.mode : "off";
    },
    datasets: { push: (name, points) => active().datasets.push(name, points), pull: (name, o) => active().datasets.pull(name, o) },
    queue: { push: (name, items) => active().queue.push(name, items) },
    run(start) {
      lookIfDue();
      try {
        return active().run(start);
      } catch {
        return none.run(start);
      }
    },
    evaluation: (start) => active().evaluation(start),
    flush: async () => {
      await backend?.flush().catch(() => {});
    },
    tracing() {
      lookIfDue();
      return { on, mode: options.mode, reason, checkedAt: lastLook === null ? null : new Date(lastLook).toISOString() };
    },
    async start() {
      lookIfDue();
      await inFlight;
    },
    async settled() {
      await inFlight;
    },
  };
}
