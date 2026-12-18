// Verify's checks run beside the reviewer, in a clean clone and a container of their own, so the review's minutes and the checks' overlap: first the steady
// checks (lint, types, format: they read only the code), then the test checks, on a larger share of the sandbox because they are CPU-bound.
// Nothing here is trusted over what the stage does itself: any trouble (the clone, the container, an exit 127, an abort) ends it with no answer, and the
// stage runs those checks after the review as it always did. What a reviewer's commit (test files only) can change is run again after the review.
import type { ServiceSpec } from "@hardness/contracts";

import type { ExecResult } from "@application/shared/ports/process.ts";
import type { Trust } from "@hardness/domain/shared";
import { type SessionExec, openChecksSession } from "./checks-session.ts";

/** The share of the repository's CPUs and memory the steady checks take while the reviewer has its own container: a quarter of the CPUs (type checks are
 *  single-threaded for the most part) and half the memory. */
export const STEADY_SHARE = { cpu: 0.25, memory: 0.5 } as const;
/** The share the test checks take beside the reviewer. Memory is the steady checks' half: the two never run at once (one container, the steady checks first),
 *  so the reviewer's container keeps the other half. CPUs are half, not a quarter: test runners spread over cores, and a check a signal killed here runs
 *  again alone at full size (`diedOfMemory`), so a share that is too small costs a retry, never a wrong answer. */
export const BESIDE_TEST_SHARE = { cpu: 0.5, memory: 0.5 } as const;
/** How long a reviewer's blocker waits for the steady checks that are still running before they are stopped and reported as not finished. */
export const STEADY_GRACE_MS = 2 * 60_000;

export interface Early {
  result: ExecResult;
  /** How long the check took. */
  ms: number;
}

export interface SteadyFinished {
  /** The commit the clone was made at: the answers hold for a review clone at the same head. */
  commit: string;
  /** What each check that finished answered, by name. A check that did not finish is not here. */
  early: Map<string, Early>;
}

export interface SteadyRun {
  /** Starts the checks (once the reviewer's container runs, so two installs do not share the cache at once). */
  go(): void;
  /** Whether `go` was called. */
  readonly began: boolean;
  /** Waits for them (they must have been started), at most `graceMs` when given; null when they did not finish or could not run. A run never started waits for nothing and answers null at `dispose`. */
  result(graceMs?: number): Promise<SteadyFinished | null>;
  /** Stops anything still running and removes the clone. */
  dispose(): Promise<void>;
}

type CheckOptions = { idleTimeoutMs?: number; env?: NodeJS.ProcessEnv; cwd?: string; signal?: AbortSignal; timeoutMs?: number; services?: Record<string, ServiceSpec>; repoPath?: string; image?: string; trust?: Trust; secrets?: string[]; share?: { cpu: number; memory: number }; verifyCache?: { names: readonly string[]; card: string; role: "change" | "base" } };

export interface SteadyOptions<F extends (command: string, args: string[], options: CheckOptions) => Promise<ExecResult>> {
  /** Verify's own check cache for these checks (the change's role), when luna.yaml lists the variables. */
  verifyCache?: { names: readonly string[]; card: string; role: "change" | "base" };
  /** In the order they run. A test check (`tests`) runs in the repository's services (`services`), as the stage's own checks do; the others read only the code. */
  commands: Array<{ name: string; argv: string[]; secrets?: string[]; tests?: boolean }>;
  /** The share the test checks take; `BESIDE_TEST_SHARE` when absent. */
  testShare?: { cpu: number; memory: number };
  /** The repository's services, for the test checks. */
  services?: Record<string, ServiceSpec>;
  /** A check that prints nothing for this long is stopped as hung, and gives no answer. */
  idleTimeoutMs?: number;
  exec: SessionExec<F>;
  /** A clean clone of the card at its head, for the checks alone. */
  make: () => Promise<{ path: string; commit: string }>;
  remove: (path: string) => Promise<void>;
  signal: AbortSignal;
  budgetMs: number;
  env: NodeJS.ProcessEnv;
  trust: Trust;
  repoPath?: string;
  image?: string;
  /** What a check's container was refused, to log as the stage does for its own checks. */
  blocked?: (rows: unknown) => Promise<void>;
}

export function startSteady<F extends (command: string, args: string[], options: CheckOptions) => Promise<ExecResult>>(o: SteadyOptions<F>): SteadyRun {
  const abort = new AbortController();
  const stop = () => abort.abort();
  if (o.signal.aborted) stop();
  else o.signal.addEventListener("abort", stop, { once: true });
  let release!: () => void;
  let began = false;
  const started = new Promise<void>((resolve) => (release = resolve));
  const go = () => {
    began = true;
    release();
  };
  let path: string | null = null;
  const run = (async (): Promise<SteadyFinished | null> => {
    await started;
    if (abort.signal.aborted) return null;
    try {
      const clone = await o.make();
      path = clone.path;
      // The steady checks need no services. A session is opened only for services, so those run through the exec directly.
      const withServices = o.commands.some((c) => c.tests) ? (o.services ?? {}) : {};
      const pass = await openChecksSession(o.exec, { cwd: clone.path, trust: o.trust, ...(o.repoPath ? { repoPath: o.repoPath } : {}), services: withServices });
      const early = new Map<string, Early>();
      try {
        for (const c of o.commands) {
          if (abort.signal.aborted) return null;
          const began = Date.now();
          const result = await pass.exec(c.argv[0]!, c.argv.slice(1), {
            cwd: clone.path,
            signal: abort.signal,
            timeoutMs: o.budgetMs,
            env: o.env,
            services: c.tests ? withServices : {},
            trust: o.trust,
            share: { ...(c.tests ? (o.testShare ?? BESIDE_TEST_SHARE) : STEADY_SHARE) },
            ...(o.idleTimeoutMs ? { idleTimeoutMs: o.idleTimeoutMs } : {}),
            ...(o.verifyCache ? { verifyCache: o.verifyCache } : {}),
            ...(o.repoPath ? { repoPath: o.repoPath } : {}),
            ...(c.secrets && c.secrets.length > 0 ? { secrets: c.secrets } : {}),
            ...(o.image ? { image: o.image } : {}),
          });
          if (abort.signal.aborted) return null;
          await o.blocked?.((result as { blocked?: unknown }).blocked);
          // A command the image lacks is an escalation the stage reports from its own run; one that hit the budget says nothing of the code.
          if (result.code === 127 || result.idle || (result.code !== 0 && Date.now() - began >= o.budgetMs)) break;
          early.set(c.name, { result, ms: Date.now() - began });
        }
      } finally {
        await pass.close();
      }
      return { commit: clone.commit, early };
    } catch {
      return null;
    }
  })();
  return {
    go,
    get began() {
      return began;
    },
    async result(graceMs) {
      if (graceMs === undefined) return run;
      return Promise.race([run, new Promise<null>((resolve) => setTimeout(() => resolve(null), graceMs).unref())]);
    },
    async dispose() {
      o.signal.removeEventListener("abort", stop);
      stop();
      release();
      await run.catch(() => null);
      if (path) await o.remove(path).catch(() => {});
    },
  };
}
