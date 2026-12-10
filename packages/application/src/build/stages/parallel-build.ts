// The parallel phase of Build (RFC 0014), after the tests step and before the ordinary implementing run. A big plan's independent groups of steps are built at
// once, each by an implementing run in a workspace of its own made at the card's tip (like a helper's, packages/adapters/src/git/helper.ts). When one passes, the machine
// takes its commits, checked, cherry-picks them onto the card's tip by plumbing and moves the branch by fast-forward; its steps are then committed in the card's
// ledger (the `build.writer` rows, packages/domain/src/build/writer-ledger.ts). Whatever does not land is left undone and the ordinary run builds it: nothing a writer ends as is a
// gate, and nothing that goes wrong here fails the stage. The card's own folder has no container in it while the phase runs.
import { Ledger, type LedgerSlice, Slice, oneLine } from "@hardness/contracts";

import type { GitPort } from "@application/shared/ports/git.ts";
import { MAX_WRITER_COMMITS } from "@hardness/domain/shared";
import { workingNow } from "@hardness/domain/build";
import { safe } from "@hardness/domain/shared";
import { resumeLedger } from "@hardness/domain/build";
import { type HostCapacity, fitToHost } from "@hardness/domain/shared";
import { approvedPlan } from "@hardness/domain/pipeline";
import { type LandedStep, landedCommits } from "@hardness/domain/build";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { isGuardBlocked } from "@application/shared/guard-blocked.ts";
import type { BuildTestsDeps } from "./build-tests.ts";
import type { AgentExtra } from "./pack-runner.ts";
import { addUsage } from "./usage.ts";

/** The most writers at once, whatever a repository asks for. */
export const MAX_WRITERS = 8;

/** A group of a plan's steps (1-based numbers) that shares no file with another (packages/domain/src/planning/step-groups.ts). `needs` are the steps outside it that must be done before it starts. */
export interface StepGroupLike {
  steps: number[];
  files: string[];
  estLoc: number;
  needs: number[];
}

/** How a plan's steps fall into groups (packages/domain/src/planning/step-groups.ts). */
export interface Grouping {
  groupsOf(slices: Slice[]): StepGroupLike[];
  remaining(groups: StepGroupLike[], doneSteps: ReadonlySet<number>): StepGroupLike[];
  /** The groups whose needs are all done, largest first, at most `n`. */
  independent(groups: StepGroupLike[], n: number, doneSteps: ReadonlySet<number>): StepGroupLike[];
}

/** Whether two of the groups can be ready at the same time at some point: a pure chain of groups never can, and writers would only add to its cost. */
export function everTwoReady(groups: readonly StepGroupLike[], doneSteps: ReadonlySet<number>): boolean {
  const done = new Set(doneSteps);
  let left = [...groups];
  for (;;) {
    const ready = left.filter((g) => g.needs.every((n) => done.has(n)));
    if (ready.length !== 1) return ready.length > 1;
    for (const step of ready[0]!.steps) done.add(step);
    left = left.filter((g) => g !== ready[0]);
  }
}

type Implement = BuildTestsDeps["implement"];
type ImplementExtra = Parameters<Implement>[1];

/** What a writer's run takes besides its context: its workspace and steps, and the tests it may not change. */
export interface WriterExtra extends Pick<AgentExtra, "scenarioTests" | "testsFiles" | "inlineTests"> {
  workspace: { path: string; branch: string };
  writer: NonNullable<AgentExtra["writer"]>;
}

/** Why fewer writers run than were asked for. */
export type NoRoom = "host_capacity" | "one_codex_login" | "git_too_old";

export interface ParallelBuildDeps {
  /** `build.writers` and `build.parallel_min_steps` of the card's repository. */
  settings(repoPath: string): Promise<{ writers: number; parallelMinSteps: number }>;
  /** How steps are grouped; null: no grouping is known and the phase never runs. */
  grouping: Grouping | null;
  /** How many writers the host and the engine's login can give, of those asked for (`writerRoom`); absent, as many as asked. */
  room?(context: StageContext, writers: number): Promise<{ writers: number; why?: NoRoom }>;
  /** The card's ledger as its earlier runs and landings left it. */
  ledger(taskId: string): Promise<Ledger | null>;
  /** The machine's committer identity on the commits it picks. */
  identity(repoPath: string): Promise<{ name: string; email: string } | null>;
  runWriter(context: StageContext, extra: WriterExtra): Promise<StageResult>;
  workspaces: Pick<GitPort["helperWorkspace"], "make" | "remove">;
  git: {
    /** The card's branch tip, in the machine's repository. */
    tip(cardPath: string): Promise<string>;
    /** What the card's folder holds uncommitted. */
    dirty(cardPath: string): Promise<string[]>;
    isAncestor: GitPort["isAncestor"];
    takeHelperCommits: GitPort["takeHelperCommits"];
    pickOnto: GitPort["pickOnto"];
    /** Moves the card's branch forward and brings the card's folder along. */
    landPicked: GitPort["landPicked"];
    /** Finishes a landing the machine's end cut in two. */
    settleLanding: GitPort["settleLanding"];
    dropHelperRefs: GitPort["dropHelperRefs"];
  };
  /** The branch moved to `tip`: shown in the user's repository, checkpointed. A failure is a note. */
  landed?(context: StageContext, tip: string): Promise<void>;
  /** The clock of working time; `workingNow` by default. */
  now?(): number;
}

/** How many writers run at once: what is asked for, held to one on a login one run holds at a time, and to what the host has room for at the repository's
 *  container size (a size for writing, `sandbox.writing`, makes a writer small: then the host is not the limit). One is no parallel phase. */
export function writerRoom(input: { writers: number; size: { cpu: number; memoryGb: number }; host: HostCapacity | null; writing: boolean; exclusiveLogin: boolean }): { writers: number; why?: NoRoom } {
  if (input.exclusiveLogin && input.writers > 1) return { writers: 1, why: "one_codex_login" };
  if (input.writing) return { writers: input.writers };
  let writers = input.writers;
  while (writers > 1 && fitToHost({ cpu: input.size.cpu * writers, memoryGb: input.size.memoryGb * writers }, input.host).clamped) writers -= 1;
  return writers === input.writers ? { writers } : { writers, why: "host_capacity" };
}

/** Why a writer's work was dropped: an enum, for the `build.writer` row. */
type Dropped = "workspace" | "failed" | "needs_input" | "escalated" | "test_change" | "rate_limited" | "aborted" | "no_commits" | "conflict" | "branch_moved" | "locked_file" | "refused";
type Ended = "done" | "nothing_ready" | "nothing_landed" | "rate_limited" | "test_change" | "branch_moved" | "budget" | "aborted" | "guard_blocked";

/** What the phase came to, kept outside it so nothing is lost if it throws. */
interface Phase {
  ran: boolean;
  /** The card's tip when it began. */
  base?: string;
  usage: StageResult["usage"];
  events: NonNullable<StageResult["events"]>;
  landed: number;
  dropped: number;
  steps: LandedStep[];
  outOfMap: string[];
  /** The first writer result that the stage guard held. The stage ends held with it, and nothing more lands. */
  guardBlocked?: StageResult;
}

const LEDGER_ROWS = new Set(["slice.red", "slice.green", "slice.committed"]);
const line = (text: unknown): string => safe(oneLine(typeof text === "string" ? text : "", 200)).slice(0, 200);
const message = (error: unknown): string => (error instanceof Error ? error.message : String(error));
const plain = (path: string): string => path.replace(/^\.\//, "");

/** Wraps Build's implementing run with the parallel phase. A fix run of a failed sweep, a run a restart attached to and a card with no plan go straight to it. */
export function withWriters(implement: Implement, deps: ParallelBuildDeps): Implement {
  return async (context, extra) => {
    if (context.resume || extra.sweepFailures?.length || context.task.route !== "feature") return implement(context, extra);
    const now = deps.now ?? workingNow;
    // The machine may have stopped between moving the branch and writing the folder: an agent started there would commit the landed work away.
    if (context.task.worktreePath) await deps.git.settleLanding(context.task.worktreePath);
    const began = now();
    const phase: Phase = { ran: false, usage: undefined, events: [], landed: 0, dropped: 0, steps: [], outOfMap: [] };
    try {
      await runPhase(context, extra, deps, phase, began, now);
    } catch (error) {
      // Whatever went wrong here is not the stage's: it is said once and the ordinary run builds what is left.
      await emit(context, "build.phase", { state: phase.ran ? "end" : "skipped", why: "error", reason: line(message(error)), ...(phase.ran ? { landed: phase.landed, dropped: phase.dropped } : {}) });
    }
    if (!phase.ran) return implement(context, extra);
    const withPhase = (result: StageResult): StageResult => {
      const usage = addUsage(phase.usage, result.usage);
      return {
        ...result,
        ...(usage ? { usage } : {}),
        ...(phase.events.length || result.events ? { events: [...phase.events, ...(result.events ?? [])] } : {}),
        detail: { ...result.detail, writers: { landed: phase.landed, dropped: phase.dropped, steps: phase.steps.length } },
      };
    };
    // A landing that threw half way is finished before an agent starts in the folder.
    if (context.task.worktreePath) await deps.git.settleLanding(context.task.worktreePath);
    if (phase.guardBlocked) return withPhase(phase.guardBlocked);
    if (context.signal.aborted) return withPhase({ outcome: "fail", detail: { error: "aborted" } });
    const left = context.budgetMinutes === undefined ? undefined : context.budgetMinutes - (now() - began) / 60_000;
    if (left !== undefined && left <= 0) return withPhase({ outcome: "escalated", detail: { escalation: "other", reason: "Build's budget is spent: the card has no minutes left for the next run; a person decides", budgetSpent: true } });
    // A card with no tests commit is measured from where its first run began: that is before the writers, not the ordinary run's own start.
    const scopeBase = extra.scopeBase ?? (context.firstInputCommit === undefined && context.attempt === 1 ? phase.base : undefined);
    return withPhase(
      await implement(
        {
          ...context,
          ...(left !== undefined ? { budgetMinutes: left } : {}),
          ...(phase.outOfMap.length ? { acceptedOutOfMap: [...new Set([...(context.acceptedOutOfMap ?? []), ...phase.outOfMap])] } : {}),
        },
        scopeBase ? { ...extra, scopeBase } : extra,
      ),
    );
  };
}

/** Logs a row; false when it could not be. */
async function emit(context: StageContext, kind: "build.phase" | "build.writer", payload: Record<string, unknown>): Promise<boolean> {
  try {
    await context.emit?.(kind, payload);
    return true;
  } catch (error) {
    await context.note?.(`${kind} was not logged: ${line(message(error))}`).catch(() => {});
    return false;
  }
}

async function runPhase(context: StageContext, extra: ImplementExtra, deps: ParallelBuildDeps, phase: Phase, began: number, now: () => number): Promise<void> {
  const { task } = context;
  const listed = approvedPlan(context.approvals)?.slices ?? [];
  if (!task.repoPath || listed.length === 0) return;
  const settings = await deps.settings(task.repoPath);
  if (settings.writers <= 1 || listed.length < settings.parallelMinSteps) return;
  const skip = async (why: string, more: Record<string, unknown> = {}): Promise<void> => void (await emit(context, "build.phase", { state: "skipped", why, ...more }));

  const slices = listed.flatMap((s) => (Slice.safeParse(s).success ? [Slice.parse(s)] : []));
  // A step that is not one shifts every number after it: no group of such a plan can be trusted.
  if (slices.length !== listed.length) return skip("plan_unreadable");
  if (!task.worktreePath || !task.branch) return skip("no_workspace");
  const card = { path: task.worktreePath, branch: task.branch, repo: task.repoPath };
  if (!deps.grouping) return skip("no_grouping");
  const grouping = deps.grouping;

  // The card's ledger as a resumed run would read it: a committed step counts only while its commit is on the branch.
  const start = await deps.git.tip(card.path);
  const previous = await deps.ledger(task.id);
  const kept = new Set<string>();
  for (const row of previous?.slices ?? []) if (row.status === "committed" && row.commit && (await deps.git.isAncestor(card.path, row.commit, start).catch(() => false))) kept.add(row.commit);
  const ledger = resumeLedger({ planned: slices, previous, reachable: (sha) => kept.has(sha) });
  const done = new Set((ledger?.slices ?? []).filter((s) => s.status === "committed").map((s) => s.id));
  const undone = slices.length - done.size;
  if (undone < settings.parallelMinSteps) return;
  const all = grouping.groupsOf(slices);
  if (all.length === 0) return skip("no_groups");
  const open = grouping.remaining(all, done);
  if (open.length < 2 || !everTwoReady(open, done)) return;

  const asked = Math.min(settings.writers, MAX_WRITERS);
  const room = (await deps.room?.(context, asked)) ?? { writers: asked };
  if (room.writers < 2) return skip(room.why ?? "host_capacity", { writers: 1, groups: open.length });
  const writers = room.writers;
  // Work left in the folder (an escalated run's, kept for the next one) is the ordinary run's to find: no branch moves under it.
  if ((await deps.git.dirty(card.path)).length > 0) return skip("uncommitted_work");
  const identity = (await deps.identity(card.repo).catch(() => null)) ?? { name: "Luna Machine", email: "luna@localhost" };

  phase.ran = true;
  phase.base = start;
  // The run's base commit on the machine's record is set by its first start (later ones leave it): without a tests commit no container of this run has set it,
  // and after a landing it would be too late. The name is no container's, so a restart re-attaches to nothing.
  if (!extra.scopeBase) await context.started?.({ container: `hardness-${task.id.slice(0, 8)}-implementing-${context.attempt}-writers`, inputCommit: start }).catch(() => {});
  await emit(context, "build.phase", { state: "start", groups: open.length, writers, steps: undone, ...(room.why ? { why: room.why } : {}) });

  /** One operation at a time on the card's repository: making a workspace from its tip, and landing on it. */
  let chain: Promise<unknown> = Promise.resolve();
  const serial = <T>(fn: () => Promise<T>): Promise<T> => {
    const next = chain.then(fn, fn);
    chain = next.catch(() => {});
    return next;
  };
  let ended: Ended | null = null;
  let misses = 0;
  const tried = new Set<number>();
  const running = new Map<number, Promise<void>>();
  const minutesLeft = (): number | undefined => (context.budgetMinutes === undefined ? undefined : context.budgetMinutes - (now() - began) / 60_000);

  const drop = async (steps: number[], why: Dropped, reason: string, files?: string[]): Promise<void> => {
    phase.dropped += 1;
    misses += 1;
    if (why === "rate_limited" || why === "test_change" || why === "branch_moved") ended ??= why;
    else if (misses >= writers) ended ??= "nothing_landed";
    await emit(context, "build.writer", { state: "dropped", steps, why, ...(reason ? { reason: line(reason) } : {}), ...(files?.length ? { files: files.slice(0, 20).map((f) => safe(f).slice(0, 200)) } : {}) });
  };

  /** A finished writer's commits onto the card's branch; what cannot be is dropped. The branch moves only here, by compare-and-swap, forward. */
  const land = async (steps: number[], base: string, workspace: string, locked: string[], result: StageResult): Promise<void> => {
    const first = steps[0]!;
    const taken = await deps.git.takeHelperCommits(card.path, workspace, task.id, first, base, { locked, maxCommits: MAX_WRITER_COMMITS });
    if (!taken.ok) return drop(steps, taken.reason === "locked_file" ? "locked_file" : "refused", `${taken.reason}: ${taken.detail}`, taken.files);
    if (taken.commits.length === 0) return drop(steps, "no_commits", "");
    const tip = await deps.git.tip(card.path);
    const picked = await deps.git.pickOnto(card.path, tip, taken.commits, identity, `Luna-Writer: steps ${steps.join(", ")}`, { task: task.id, slice: first });
    if (!picked.ok) return picked.conflict ? drop(steps, "conflict", "", picked.files) : drop(steps, "refused", picked.reason);
    // Nothing is put on the branch of a stage that was stopped.
    if (context.signal.aborted) return drop(steps, "aborted", "");
    const moved = await deps.git.landPicked(card.path, card.branch, tip, picked.tip);
    if (!moved.ok) return drop(steps, "branch_moved", moved.reason);
    const ledgerOf = Ledger.safeParse(result.detail?.ledger);
    const rows = landedCommits(ledgerOf.success ? ledgerOf.data : null, new Map(steps.map((n) => [n, slices[n - 1]!.title])), taken.commits, picked.picked);
    const outOfMap = declaredOf(result);
    phase.landed += 1;
    misses = 0;
    phase.outOfMap.push(...outOfMap);
    const onBranch = (sha: unknown): string | undefined => (typeof sha === "string" && sha.length >= 7 ? picked.picked[taken.commits.findIndex((c) => c.startsWith(sha))] : undefined);
    phase.events.push(
      ...ledgerRows(result).flatMap((e) => {
        if (e.kind !== "slice.committed") return [e];
        const commit = onBranch(e.payload.commit);
        return commit ? [{ ...e, payload: { ...e.payload, commit } }] : [];
      }),
    );
    // A step is done once it is on the branch and in the card's ledger, which is this row: what needs it may start only then.
    const recorded = await emit(context, "build.writer", { state: "landed", steps, rows, commits: picked.picked, tip: picked.tip, ...(outOfMap.length ? { outOfMap } : {}) });
    if (recorded) {
      phase.steps.push(...rows);
      for (const row of rows) done.add(row.id);
    }
    await deps.landed?.(context, picked.tip).catch((error) => context.note?.(`the branch moved but could not be shown: ${line(message(error))}`).catch(() => {}));
  };

  /** One writer from its workspace to its end; never rejects. */
  const build = async (group: StepGroupLike): Promise<void> => {
    const steps = group.steps.filter((n) => !done.has(n));
    const first = steps[0]!;
    let workspace: { path: string; branch: string } | null = null;
    try {
      let base: string;
      try {
        [base, workspace] = await serial(async () => {
          const tip = await deps.git.tip(card.path);
          return [tip, await deps.workspaces.make(card.path, tip, task.id, first, 1)] as const;
        });
      } catch (error) {
        return await drop(steps, "workspace", message(error));
      }
      const mine = new Set(group.files.map(plain));
      const others = [...new Set(all.filter((g) => !g.steps.some((n) => group.steps.includes(n))).flatMap((g) => g.files.map(plain)))].filter((f) => !mine.has(f));
      const unlocked = new Set([...(context.unlockedTests ?? []), ...(extra.inlineTests ?? [])]);
      const locked = [...new Set([...others, ...(extra.testsFiles ?? []).filter((f) => !unlocked.has(f))])];
      const rows: LedgerSlice[] = steps.map((id) => ({ id, title: slices[id - 1]!.title, status: "pending", commit: null, estLoc: slices[id - 1]!.est_loc, actualLoc: null, note: null }));
      const minutes = minutesLeft();
      await emit(context, "build.writer", { state: "started", steps, base });
      let result: StageResult;
      try {
        result = await deps.runWriter(
          { ...context, runId: `${context.runId}-writer-${first}`, started: undefined, resume: undefined, priorFindings: [], ...(minutes !== undefined ? { budgetMinutes: minutes } : {}) },
          {
            workspace: { path: workspace.path, branch: workspace.branch },
            writer: { steps, locked: others, ledger: { schema: 1, slices: rows } },
            ...(extra.scenarioTests?.length ? { scenarioTests: extra.scenarioTests } : {}),
            ...(extra.testsFiles?.length ? { testsFiles: extra.testsFiles } : {}),
            ...(extra.inlineTests?.length ? { inlineTests: extra.inlineTests } : {}),
          },
        );
      } catch (error) {
        result = { outcome: "fail", detail: { error: message(error) } };
      }
      phase.usage = addUsage(phase.usage, result.usage);
      // A writer the guard held ends the stage held. What the other writers made is not landed.
      if (isGuardBlocked(result)) {
        phase.guardBlocked ??= result;
        ended ??= "guard_blocked";
      }
      const why = phase.guardBlocked ? (endedAs(result, context.signal.aborted) ?? "escalated") : endedAs(result, context.signal.aborted);
      const before = phase.landed;
      if (why) await drop(steps, why, String(result.detail?.error ?? result.detail?.reason ?? result.detail?.summary ?? ""));
      else {
        const at = workspace.path;
        await serial(() => land(steps, base, at, locked, result));
        if (phase.landed > before) return;
      }
      // A dropped writer's reds and greens were work: they count in Build's budget. Its commits are on no branch.
      phase.events.push(...ledgerRows(result).filter((e) => e.kind !== "slice.committed"));
    } catch (error) {
      await drop(steps, "failed", message(error));
    } finally {
      if (workspace) {
        const path = workspace.path;
        await deps.git.dropHelperRefs(card.path, task.id, first).catch(() => {});
        await deps.workspaces.remove(path).catch((error) => context.note?.(`a writer's workspace was not removed: ${line(message(error))}`).catch(() => {}));
      }
    }
  };

  for (;;) {
    while (!ended && !context.signal.aborted && running.size < writers) {
      const left = minutesLeft();
      if (left !== undefined && left <= 0) {
        ended = "budget";
        break;
      }
      // The groups share no file, so any that is ready may run beside those that are running; one whose needs did not land is never ready.
      const waiting = open.filter((g) => !tried.has(g.steps[0]!));
      const next = waiting.length > 0 ? grouping.independent(waiting, 1, done)[0] : undefined;
      if (!next || tried.has(next.steps[0]!)) break;
      const key = next.steps[0]!;
      tried.add(key);
      running.set(key, build(next).finally(() => running.delete(key)));
    }
    if (running.size === 0) break;
    await Promise.race(running.values());
  }
  await emit(context, "build.phase", { state: "end", why: context.signal.aborted ? "aborted" : (ended ?? (tried.size < open.length ? "nothing_ready" : "done")), groups: open.length, writers, landed: phase.landed, dropped: phase.dropped, steps: phase.steps.length });
}

/** Why a writer's run is not taken in, or null when it passed. */
function endedAs(result: StageResult, aborted: boolean): Dropped | null {
  if (aborted) return "aborted";
  if (result.rateLimited) return "rate_limited";
  if (result.outcome === "pass") return null;
  return result.outcome === "test_change" || result.outcome === "escalated" || result.outcome === "needs_input" ? result.outcome : "failed";
}

const ledgerRows = (result: StageResult): NonNullable<StageResult["events"]> => (result.events ?? []).filter((e) => LEDGER_ROWS.has(e.kind));

/** The files a writer declared outside the plan; its own scope check passed with them. */
function declaredOf(result: StageResult): string[] {
  const listed = (result.detail?.answer as { outOfMap?: unknown } | null | undefined)?.outOfMap;
  return Array.isArray(listed) ? listed.flatMap((e) => (typeof (e as { path?: unknown } | null)?.path === "string" && (e as { path: string }).path ? [(e as { path: string }).path] : [])) : [];
}
