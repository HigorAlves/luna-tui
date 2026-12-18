// The prepare step: a repository's own commands (`sandbox.prepare` in its luna.yaml), run once in the sandbox after an install succeeded, in every
// clone the machine makes for checks. An install runs with lifecycle scripts off, so a clone has no built workspace packages; a check or the
// reviewer then fails on a missing build output (`ERR_MODULE_NOT_FOUND` for a package's `dist/`). The repository says what builds them; the
// machine knows no tool. The commands come from the user's checkout, never from the card, and run like any check: the repository's image, size,
// cache volume and check list, no secret and no credential. A repository that sets none gets no step.
//
// It is a function of its own, called after `ensureInstalled` (`withPrepare`): the install step does not know it. Its result is kept in the install's
// stamp (`<state>/tasks/<task>/install/<sha1 of the clone>.json`, field `prepared`), so a reused clone does not run it again; an install that runs
// rewrites the stamp, and the commands run again over the new dependencies.
import { createHash, randomUUID } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";

import { type SandboxExec } from "@application/shared/ports/sandbox.ts";
import type { BlockedRow } from "@application/shared/ports/sandbox.ts";
import type { ExecResult } from "@application/shared/ports/process.ts";
import { lostInstallOf } from "@hardness/domain/sandbox";
import { safe } from "@hardness/domain/shared";
import { sandboxSizeOf } from "@hardness/domain/shared";
import type { EgressPolicy } from "./egress-policy.ts";
import { type InstallDeps, type InstallInput, type InstallOutcome, type StepTiming, changedSince } from "./install.ts";

const STEP_TIMEOUT_MS = 30 * 60_000;
const TAIL_LINES = 40;

export type PrepareDeps = Pick<InstallDeps, "stateDir" | "policies" | "repoImages" | "sandbox" | "exec" | "removeNested" | "dirtyFiles" | "restoreFiles"> & {
  /** The repository's devcontainer `containerEnv`, for the commands' own container. */
  containerEnvOf?(repoPath: string): Promise<Record<string, string>>;
  egress?: EgressPolicy;
};

const tail = (text: string): string => safe(text.trimEnd().split("\n").slice(-TAIL_LINES).join("\n")).slice(0, 2000);

/** The most telling line of a failed run: the last one that names an error, else the last line. */
function failingLine(text: string): string {
  const lines = text.split("\n").map((l) => l.trim()).filter(Boolean);
  const named = [...lines].reverse().find((l) => /\b(error|failed|cannot|can't|not found|denied|refused)\b/i.test(l));
  return safe(named ?? lines.at(-1) ?? "").slice(0, 300);
}

/** The install's stamp for a clone: the file `ensureInstalled` writes, which this step adds a field to. */
const stampOf = (stateDir: string, taskId: string, workspace: string): string => join(stateDir, "tasks", taskId, "install", `${createHash("sha1").update(workspace).digest("hex")}.json`);

/** Runs the repository's prepare commands in the clone unless its stamp says they were run since the last install. */
export async function ensurePrepared(deps: PrepareDeps, input: InstallInput): Promise<InstallOutcome> {
  const none: InstallOutcome = { ok: true, ran: [], notes: [], blocked: [] };
  const policy = await deps.policies.for(input.repoPath);
  const commands = policy.factory.sandbox.prepare ?? [];
  if (commands.length === 0) return none;
  const key = createHash("sha1").update(JSON.stringify(commands)).digest("hex");
  const stamp = stampOf(deps.stateDir, input.taskId, input.workspace);
  const stamped = await readFile(stamp, "utf8").then((t) => JSON.parse(t) as Record<string, unknown>, () => ({}) as Record<string, unknown>);
  if (stamped.prepared === key) return none;

  const image = (await deps.repoImages.ensure(input.repoPath, input.signal, input.taskId)).image;
  const spec = deps.egress ? await deps.egress.for({ repoPath: input.repoPath, kind: "check" }) : undefined;
  const containerEnv = (await deps.containerEnvOf?.(input.repoPath)) ?? {};
  const limits = sandboxSizeOf(policy, input.trust);
  const blocked: BlockedRow[] = [];
  const ran: string[] = [];
  const timings: StepTiming[] = [];
  let failed: string | null = null;
  const dirtyBefore = await deps.dirtyFiles(input.workspace).catch(() => []);
  for (const command of commands) {
    const began = Date.now();
    const result: ExecResult & { blocked?: BlockedRow[] } = await deps.exec(
      { name: `hardness-prepare-${randomUUID().slice(0, 8)}`, image, worktree: input.workspace, limits, argv: ["sh", "-c", command], env: { ...containerEnv, HARDNESS_STAGE: "prepare" }, cacheVolume: deps.sandbox.cacheVolumeFor(input.repoPath, limits.cacheTrust), ...(spec ? { egress: spec } : {}) } satisfies SandboxExec,
      { ...(input.signal ? { signal: input.signal } : {}), timeoutMs: STEP_TIMEOUT_MS },
    );
    blocked.push(...(result.blocked ?? []));
    timings.push({ phase: "prepare", step: command, ms: Math.max(0, Date.now() - began) });
    if (result.code !== 0) {
      // Never a stop: the card's own change may be what does not build yet, and Build is who makes it build; the checks and the review say what is red.
      const output = `${result.stdout}\n${result.stderr}`;
      failed = `the prepare command \`${command}\` failed (exit ${result.code}), so the clone is not fully built: ${failingLine(output)}`.slice(0, 600);
      break;
    }
    ran.push(command);
  }
  const notes: string[] = failed ? [failed] : [];
  // The command exits 0 and the install is gone with its container, so only a note can tell the card.
  for (const command of ran) {
    const lost = lostInstallOf(command);
    if (lost) notes.push(lost);
  }
  // As after an install: what the commands left cannot change the card's code. A nested repository is removed, a tracked file they touched is put back.
  const leftRepos = deps.removeNested(input.workspace);
  if (leftRepos.length > 0) notes.push(`the prepare commands left a nested repository (${leftRepos.join(", ")}); it was removed`);
  const changed = changedSince(dirtyBefore, await deps.dirtyFiles(input.workspace));
  // A failed one leaves no stamp: the next run tries again. The stamp comes before the clean-up, which must not make every later run fail the same way.
  if (!failed) {
    await mkdir(join(stamp, ".."), { recursive: true });
    await writeFile(stamp, JSON.stringify({ ...stamped, prepared: key }));
  }
  if (changed.length > 0) {
    await deps.restoreFiles(input.workspace, input.commit, changed);
    notes.push(`restored tracked files the prepare commands changed (${changed.slice(0, 10).join(", ")})`);
  }
  return { ok: true, ran, notes, blocked, ...(timings.length > 0 ? { timings } : {}) };
}

/** An install that runs the prepare step after it: the install's own stop is returned as it is and nothing is prepared over a failed install. */
export function withPrepare(install: (input: InstallInput) => Promise<InstallOutcome>, prepare: (input: InstallInput) => Promise<InstallOutcome>): (input: InstallInput) => Promise<InstallOutcome> {
  return async (input) => {
    const installed = await install(input);
    if (!installed.ok) return installed;
    const prepared = await prepare(input);
    if (!prepared.ok) return { ok: false, detail: prepared.detail, blocked: [...installed.blocked, ...prepared.blocked] };
    const timings = [...(installed.timings ?? []), ...(prepared.timings ?? [])];
    return { ok: true, ran: [...installed.ran, ...prepared.ran], notes: [...installed.notes, ...prepared.notes], blocked: [...installed.blocked, ...prepared.blocked], ...(timings.length > 0 ? { timings } : {}) };
  };
}
