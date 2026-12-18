// Build's tests step: before the implementer runs, a test writer makes one failing test per approved scenario, tagged `@scenario:<id>`.
// The machine checks the diff by script (`scenarioTags`), makes the commit itself, and only then runs the implementer. The feature route only.
import { type CheckContext, Plan, type PlanContext } from "@hardness/contracts";

import { workingNow } from "@hardness/domain/build";
import { approvedScenarios } from "@hardness/domain/pipeline";
import { isCommandCheck } from "@hardness/domain/verify";
import { plannedMissingModule } from "@hardness/domain/planning";
import { NOT_TAUTOLOGICAL_PROBLEM, RIGHT_REASON_PROBLEM, commonModeFailure, machineRedLines, redReviewFix, redReviewLine, redReviewOutcome, redSite, testFacts, testPassedInRun } from "@hardness/domain/build";
import { isDocsOnly } from "@hardness/domain/shared";
import { safe } from "@hardness/domain/shared";
import { isPlainRepoPath } from "@hardness/contracts";
import { type ScenarioTagFacts, numberedExcerpt, scenarioTags } from "@hardness/domain/planning";
import type { TruthSink } from "@application/agents/decision-truth.ts";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import { type RedAnswer, voteRed } from "./red-vote.ts";
import { addUsage } from "./usage.ts";
import { type SweepOutcome, environmentDetail } from "@application/verify/stages/sweep.ts";

/** A tree the writer left, or a commit the step made earlier: what git says changed, and the diff. */
export interface TestsDiff {
  nameStatus: string;
  diff: string;
  /** The new mode of each path (`git diff --raw`): a symlink (120000) or a gitlink (160000) is never a test. */
  modes?: Record<string, string>;
  /** Per `.rs` file, the line ranges of its `#[cfg(test)]` modules in the new file: Rust's inline tests. */
  testRegions?: Record<string, Array<[number, number]>>;
  /** The same, in each file before the change. */
  testRegionsBefore?: Record<string, Array<[number, number]>>;
}

export interface BuildTestsDeps {
  /** The implementer, handed the tests the step made (by scenario). */
  implement: (context: StageContext, extra: { scenarioTests?: { scenario: string; file: string }[]; /** Source files that hold Rust's inline tests, which the implementer may change. */ inlineTests?: string[]; sweepFailures?: { name: string; tail: string; own?: string[]; base?: string }[]; scopeBase?: string; /** Every path of the tests commit: none may change without a person. */ testsFiles?: string[] }) => Promise<StageResult>;
  /** The test writer, as a sub-run; a second round carries what the first left out as `plan.review`. `noTestScenarios` are the scenarios the machine asks no test for: the writer is not shown them. `machineChecks` names the same ids to the writer, so it writes no test for them (FT-002). */
  runWriter: (context: StageContext, extra: { plan?: PlanContext; noTestScenarios?: string[]; machineChecks?: string[] }) => Promise<StageResult>;
  /** The red_check decision for one scenario's test; `skipped` when it did not answer in time (it never blocks). `problems` are what a confident no said is wrong. */
  judgeRed: (check: CheckContext, repoPath: string | null, waive?: readonly string[]) => Promise<RedAnswer>;
  /** The source of the scenario's tagged test, read from the worktree, capped; null when it cannot be read. The judge reads it beside the writer's report. */
  readTest?: (worktree: string, file: string, scenario: string) => Promise<string | null>;
  /** The whole source of a tagged test file, capped; null when it cannot be read. With it the step finds the line where a red fails and numbers the excerpt. */
  readSource?: (worktree: string, file: string) => Promise<string | null>;
  /** The machine's own run of the tagged test files (the repo's test checks, narrowed to them), in the card's sandbox: the runner's output text, or null when no check can be narrowed to them or the run cannot start. */
  runTagged?: (context: StageContext, worktree: string, files: string[]) => Promise<{ text: string } | null>;
  /** Told, when the implementer turns a scenario's test green with the test file unchanged, that the red judged for it had the right reason. */
  truth?: TruthSink | null;
  /** Pushes the tests commit to the checkpoint ref before the implementer runs (a push that fails is a note, never a failure). */
  checkpoint: (context: StageContext, worktree: string, follows: "red" | "green") => Promise<void>;
  /** The regression sweep by script, after the implementer's last slice is green. */
  sweep: (context: StageContext) => Promise<SweepOutcome>;
  /** Build's budget now: whether it is spent and the minutes left, read before each fix run of a failed sweep. */
  /** The clock, for the step's shared deadline (tests inject one). */
  now?: () => number;
  budget?: (context: StageContext) => Promise<{ spent: boolean; minutesLeft: number } | undefined>;
  /** The repo's own commands (package scripts, luna.yaml checks, the toolchains' test and lint): a scenario that only runs one and expects it to pass needs no test. */
  repoCommands?: (repoPath: string) => Promise<string[]>;
  /** The repo's `holdout_cases`: the implementer must not see the scenarios, so no test is written for it to read. */
  holdout: (repoPath: string) => Promise<boolean>;
  git: {
    /** The worktree's HEAD now. */
    head: (worktree: string) => Promise<string>;
    /** Stages everything the writer left in the worktree and says what that adds to `base`, the commit the run started from. */
    pending: (worktree: string, base: string) => Promise<TestsDiff>;
    /** Commits what is staged; the sha. */
    commit: (worktree: string, subject: string, body: string) => Promise<string>;
    /** Puts the worktree back on `base`: whatever the writer left or committed is gone. */
    reset: (worktree: string, base: string) => Promise<void>;
    /** What the commit `sha` changed and its parent, when it is an ancestor of HEAD; null otherwise. The sha is the one the machine itself recorded, never one found by its subject. */
    readCommit: (worktree: string, sha: string) => Promise<(TestsDiff & { parent: string }) | null>;
    /** The one commit after `base` on the branch with the same change as `sha`: the copy a rebase replayed. Null when none or several. */
    rebasedCopy?: (worktree: string, sha: string, base: string) => Promise<string | null>;
    /** The branch the worktree is on now. */
    branch: (worktree: string) => Promise<string>;
    /** Which of `files` differ between `base` and the worktree's HEAD. */
    changedSince?: (worktree: string, base: string, files: string[]) => Promise<string[]>;
  };
}

const MAX_NAMED = 10;
/** Implementer runs a failed sweep may cause: the sweep is not a way to loop for ever. */
const MAX_SWEEP_FIXES = 2;

/** What the diff check found wrong, as lines to send back or to say: ids and plain paths only. */
function problemsOf(facts: ScenarioTagFacts): string[] {
  const path = (p: string) => (isPlainRepoPath(p) ? safe(p).slice(0, 120) : "(a path that is not a plain repository path)");
  return [
    ...(facts.missing.length ? [`no test tagged @scenario:<id> for ${facts.missing.slice(0, MAX_NAMED).join(", ")}`] : []),
    ...(facts.ambiguous.length ? [`a test line carries several scenario ids; one @scenario:<id> per line: ${facts.ambiguous.slice(0, MAX_NAMED).map(path).join(", ")}`] : []),
    ...(facts.nonTest.length ? [`only test files and fixtures beside them may change; not ${facts.nonTest.slice(0, MAX_NAMED).map(path).join(", ")}`] : []),
    ...(facts.removed.length ? [`a test file was removed: ${facts.removed.slice(0, MAX_NAMED).map(path).join(", ")}`] : []),
  ];
}

/** What the writer's next round reads. `fixes` are the machine's own second-person lines (ids, counts, plain paths): machine text, not data. `outcomes` are the scenarios' quoted outcomes, which a model wrote: they stay in a data block. */
interface SendBack { fixes: string[]; outcomes: string[] }

/** The lines of `problemsOf`, as the writer is told: second person, one action each. */
function fixesOf(facts: ScenarioTagFacts): string[] {
  const path = (p: string) => (isPlainRepoPath(p) ? safe(p).slice(0, 120) : "(a path that is not a plain repository path)");
  return [
    ...(facts.missing.length ? [`No test is tagged @scenario:<id> for ${facts.missing.slice(0, MAX_NAMED).join(", ")}. Add a tagged test for each.`] : []),
    ...(facts.ambiguous.length ? [`A test line carries several scenario ids. Put one @scenario:<id> on each line: ${facts.ambiguous.slice(0, MAX_NAMED).map(path).join(", ")}.`] : []),
    ...(facts.nonTest.length ? [`Change only test files and their fixtures. Revert: ${facts.nonTest.slice(0, MAX_NAMED).map(path).join(", ")}.`] : []),
    ...(facts.removed.length ? [`You removed a test file. Restore it: ${facts.removed.slice(0, MAX_NAMED).map(path).join(", ")}.`] : []),
  ];
}

const reviewContext = (review: SendBack): PlanContext => ({ record: null, brief: "", criteria: [], assumptions: [], slices: [], fixes: review.fixes, ...(review.outcomes.length ? { review: review.outcomes } : {}) });

export function buildTestsStep(deps: BuildTestsDeps): StageRunner {
  return async (context) => {
    const { task } = context;
    // One absolute deadline for the whole step: the minutes the card had left when it began. Every sub-run (a writer round, the implementer, a sweep fix) is
    // handed what is left of that and of the budget the store counts now, whichever is smaller; none is handed more than remains.
    const began = (deps.now ?? workingNow)();
    const deadlineMinutes = context.budgetMinutes;
    const spentResult = (): StageResult => ({ outcome: "escalated", detail: { escalation: "other", reason: "Build's budget is spent: the card has no minutes left for the next run; a person decides", budgetSpent: true } });
    /** The context for the next sub-run with its minutes clamped, or null when the budget is spent. */
    const budgeted = async (): Promise<StageContext | null> => {
      const state = await deps.budget?.(context);
      const own = deadlineMinutes === undefined ? undefined : deadlineMinutes - ((deps.now ?? workingNow)() - began) / 60_000;
      if (state?.spent || (own !== undefined && own <= 0)) return null;
      const minutes = [state?.minutesLeft, own].filter((m): m is number => m !== undefined);
      return minutes.length > 0 ? { ...context, budgetMinutes: Math.min(...minutes) } : context;
    };
    /** The records of each scenario's judged red (its last accepted round), so the implementer's green can say they were right. */
    const redRecords = new Map<string, string[]>();
    /** The implementer, and after its last slice the regression sweep: a failing check sends it round again with the check's name and output. */
    const SWEEP_FINDING_TAIL = 5_000;
    const implementSwept = async (extra: Parameters<BuildTestsDeps["implement"]>[1]): Promise<StageResult> => {
      const first = await budgeted();
      if (!first) return spentResult();
      let usage: StageResult["usage"];
      // A gate the machine runs after the implementer ended (a blocker in the scope check, files left uncommitted) is one the same agent can mend: its
      // findings go back on the same branch, once per kind, before the stage fails. A blocker that survives its round still fails the stage.
      const mended = new Set<string>();
      const implement = async (ctx: StageContext, more: Parameters<BuildTestsDeps["implement"]>[1]): Promise<StageResult> => {
        let ran = await deps.implement(ctx, more);
        usage = addUsage(usage, ran.usage);
        for (;;) {
          const kind = ran.outcome !== "fail" ? null : ran.detail?.scopeRed === true ? "scope" : Array.isArray(ran.detail?.uncommitted) ? "uncommitted" : null;
          if (!kind || mended.has(kind) || !(ran.findings?.length)) return ran;
          const again = await budgeted();
          if (!again) return ran;
          mended.add(kind);
          await context.emit?.("build.gate_failed", { kind });
          ran = await deps.implement({ ...again, priorFindings: ran.findings }, more);
          usage = addUsage(usage, ran.usage);
        }
      };
      let result = await implement(first, extra);
      for (let fixes = 0; ; fixes++) {
        // A fix run that fails still returns what every run before it spent.
        if (result.outcome !== "pass") return { ...result, ...(usage ? { usage } : {}) };
        const sweep = await deps.sweep(context);
        const summary = { status: sweep.status, ran: sweep.ran, ...(sweep.note ? { note: sweep.note } : {}), ...(sweep.failed.length ? { failed: sweep.failed.map((f) => f.name) } : {}), ...(sweep.environmental?.length ? { environmental: true, environmentalChecks: sweep.environmental.map((e) => e.name) } : {}), ...(sweep.reused ? { reused: true } : {}), ...(sweep.timings?.length ? { timings: sweep.timings } : {}), ...(sweep.memoryRetry?.length ? { memoryRetry: sweep.memoryRetry } : {}), ...(sweep.quarantined?.length ? { quarantined: sweep.quarantined } : {}) };
        // A sweep already done for this commit and these checks is not run again; the row says it was answered from the earlier one.
        if (sweep.reused) await context.emit?.("build.sweep_reused", { status: sweep.status, checks: sweep.ran.map((n) => safe(n).slice(0, 60)) });
        const done = (outcome: StageResult): StageResult => ({ ...outcome, ...(usage ? { usage } : {}), detail: { ...outcome.detail, sweep: summary } });
        if (sweep.aborted) return done({ outcome: "fail", detail: { error: "aborted" } });
        if (sweep.escalated) return done({ outcome: "escalated", detail: sweep.escalated });
        if (sweep.missingTool) {
          // The command was run twice by the sweep: a tool the image lacks does not appear on the second try. Same contract as any environment stop.
          const missing = sweep.environmental?.find((e) => sweep.missingTool!.cmd.includes(e.cmd) || e.cmd.includes(sweep.missingTool!.cmd)) ?? { name: sweep.missingTool.cmd, signature: "the command or a tool was not found (exit 127)", tail: sweep.missingTool.tail, tries: 2 };
          const detail = environmentDetail({ ...missing, name: safe(missing.name).slice(0, 80), tail: safe(missing.tail), signature: safe(missing.signature) }, true);
          return done({ outcome: "escalated", detail: { ...detail, reason: `\`${safe(sweep.missingTool.cmd).slice(0, 200)}\` cannot run: the runner image lacks the tool (${safe(sweep.missingTool.tail).slice(0, 200)})` } });
        }
        // Checks the environment ended, twice: the person or the next run sees the fault, the implementer is never handed it as a finding. Real failures beside them still go to the implementer.
        if (sweep.status === "failed" && sweep.failed.length === 0 && sweep.environmental?.length) {
          const first = sweep.environmental[0]!;
          const more = sweep.environmental.length - 1;
          const detail = environmentDetail({ ...first, name: safe(first.name).slice(0, 80), tail: safe(first.tail), signature: safe(first.signature) });
          return done({ outcome: "escalated", detail: { ...detail, ...(more > 0 ? { reason: `${detail.reason} ${more} other check${more === 1 ? "" : "s"} failed the same way.` } : {}) } });
        }
        if (sweep.status !== "failed") {
          // The build is green and swept: each scenario's test is green (the implementer runs the full suite before it commits a slice).
          for (const t of extra.scenarioTests ?? []) await context.emit?.("scenario.green", { scenario: t.scenario });
          await greenTruth(extra);
          return done(result);
        }
        const names = sweep.failed.map((f) => safe(f.name).slice(0, 60));
        if (!sweep.reused) await context.emit?.("build.sweep_failed", { checks: names });
        // The budget is read before each fix run, and the run gets the minutes that are left. A failure found again on the same commit means the fix round
        // changed nothing: another run would only repeat it.
        const next = fixes >= MAX_SWEEP_FIXES || sweep.reused ? null : await budgeted();
        if (!next) {
          // Each failing check, with its output, is a finding: the next Build run (a person's retry, a stronger engine) starts from what failed
          // (DISC-53: the run after a spent budget was handed "Prior findings: (none)").
          const findings = sweep.failed.map((f) => ({
            path: "",
            line: 0,
            start_line: null,
            severity: "test" as const,
            category: "tests" as const,
            title: `${safe(f.name).slice(0, 60)} failed in the regression sweep`,
            body: safe(f.tail).slice(-SWEEP_FINDING_TAIL),
            suggestion_code: null,
            confidence: 1,
          }));
          return { ...done({ outcome: "fail", detail: { error: `the regression sweep failed: ${names.join(", ")}`, sweepFailures: names } }), findings };
        }
        result = await implement(next, { ...extra, sweepFailures: sweep.failed });
      }
    };
    /** A scenario's test that is green, in a file nobody changed since the tests step committed it, settles that its red had the right reason. */
    const greenTruth = async (extra: Parameters<BuildTestsDeps["implement"]>[1]): Promise<void> => {
      const where = task.worktreePath;
      const tests = extra.scenarioTests ?? [];
      if (!deps.truth || !deps.git.changedSince || !extra.scopeBase || !where || tests.length === 0) return;
      const changed = await deps.git.changedSince(where, extra.scopeBase, [...new Set(tests.map((t) => t.file))]).catch(() => null);
      if (!changed) return;
      for (const t of tests) {
        if (changed.includes(t.file)) continue;
        for (const recordId of redRecords.get(t.scenario) ?? []) await deps.truth.learned({ pack: "red_check", recordId, label: { right_reason: { value: true } }, kind: "fact", source: "scenario_green", taskId: task.id }).catch(() => false);
      }
    };
    const approvedAll = approvedScenarios(context.approvals);
    // A scenario that only runs one of the repo's commands and expects it to pass is a check: no test can fail for it before the code
    // exists, so none is asked for; the sweep and Verify run the command once the code is there.
    const commands = task.repoPath && deps.repoCommands ? await deps.repoCommands(task.repoPath).catch(() => []) : [];
    const commandChecks = approvedAll.filter((s) => isCommandCheck(s, commands)).map((s) => s.id!).filter(Boolean);
    // A browser scenario (layer e2e) is run by the e2e stage in a real browser once the code exists: no red test is asked for it here.
    const browserChecks = approvedAll.filter((s) => s.layer === "e2e" && !commandChecks.includes(s.id!)).map((s) => s.id!).filter(Boolean);
    const scenarios = approvedAll.filter((s) => !commandChecks.includes(s.id!) && !browserChecks.includes(s.id!));
    if (task.route !== "feature") return deps.implement(context, {});
    if (!task.repoPath || scenarios.length === 0) return implementSwept({});
    const checksNote = { ...(commandChecks.length ? { commandChecks } : {}), ...(browserChecks.length ? { browserChecks } : {}) };

    /** What the writer's runs cost: added to the run the stage reports, so the budget counts them. */
    let writerUsage: StageResult["usage"];
    const withStep = (result: StageResult, testsStep: Record<string, unknown>): StageResult => {
      const usage = addUsage(writerUsage, result.usage);
      return { ...result, ...(usage ? { usage } : {}), detail: { ...result.detail, testsStep } };
    };
    // A plan that only rewrites documentation has nothing to test first: Build runs it without the tests step (packages/domain/src/shared/docs-only.ts). A card
    // whose tests step already committed keeps the scope measured from that commit, but nothing in it is locked: its tests are the change's
    // to fix (a test that read git history CI does not have kept a README card failing CI with the implementer forbidden to touch it).
    const gate = context.approvals.findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
    const gatePlan = Plan.safeParse(gate?.requested.plan);
    const touchpoints = gatePlan.success ? gatePlan.data.steps.flatMap((s) => s.touchpoints) : (Array.isArray(gate?.requested.slices) ? (gate!.requested.slices as Array<{ touchpoints?: unknown }>) : []).flatMap((s) => (Array.isArray(s.touchpoints) ? s.touchpoints.map(String) : []));
    if (isDocsOnly(touchpoints)) {
      const result = await implementSwept(context.testsCommit ? { scopeBase: context.testsCommit } : {});
      return withStep(result, { status: "skipped", why: "docs_only", ...(context.testsCommit ? { commit: context.testsCommit, unlocked: true } : {}) });
    }
    const subject = `test(${task.id.slice(0, 8)}): scenarios`;
    const testsOf = (facts: ScenarioTagFacts) => Object.entries(facts.tagged).map(([scenario, file]) => ({ scenario, file }));
    // A source file that holds Rust's inline tests holds production code too: the implementer changes it, so it is not a protected test file.
    const protectedOf = (nameStatus: string, facts: ScenarioTagFacts) => pathsOf(nameStatus).filter((p) => !facts.inline.includes(p));
    const worktree = task.worktreePath;
    const headMoved = (reason: string): StageResult => ({ outcome: "escalated", detail: { escalation: "head_moved", headMoved: true, reason, testsStep: { status: "failed", problems: [reason] } } });
    const pathsOf = (nameStatus: string): string[] => nameStatus.split("\n").filter((l) => l.trim()).filter((l) => !l.startsWith("D")).map((l) => l.split("\t").at(-1) ?? "").filter(Boolean);
    // Only the sha the machine itself committed (kept on a finish row the machine wrote) is the tests commit: it must still be on the branch, its parent must be the
    // commit the card's first run started from (a stage_runs row), and its own diff must pass the tag check. A resumed run reads it the same way.
    if (context.testsCommit && worktree) {
      let testsCommit = context.testsCommit;
      let read = await deps.git.readCommit(worktree, testsCommit);
      // The machine's own move onto the latest default branch replays the tests commit under a new sha: the old one is gone (DISCOVER-301) or still
      // readable on the old start (DISCOVER-300). Its one copy whose parent is the card's start is the same commit; any other move of the branch is
      // a person's, and stays head_moved.
      if ((!read || read.parent !== context.firstInputCommit) && context.firstInputCommit && deps.git.rebasedCopy) {
        const copy = await deps.git.rebasedCopy(worktree, testsCommit, context.firstInputCommit).catch(() => null);
        const copied = copy ? await deps.git.readCommit(worktree, copy) : null;
        if (copy && copied && copied.parent === context.firstInputCommit) {
          await Promise.resolve(context.emit?.("build.tests_commit_remapped", { from: testsCommit, to: copy })).catch(() => {});
          testsCommit = copy;
          read = copied;
        }
      }
      if (!read) return headMoved("the tests commit the machine made is no longer on the branch: the branch was moved, so nothing is written on it");
      // What the step recorded as already holding has no tag in the commit, by design.
      const held = new Set(context.testsHoldsToday ?? []);
      const facts = scenarioTags({ ...read, scenarios: scenarios.filter((sc) => !held.has(sc.id!)), planned: touchpoints });
      if (!context.firstInputCommit || read.parent !== context.firstInputCommit) return headMoved("the recorded tests commit does not check out against the commit the card's first run started from");
      // A plan approved after the commit (a re-plan) may add scenarios the commit has no tag for: Verify judges those. Anything else wrong with the
      // commit (a removed test, a file that is not a test, an ambiguous tag) still stops the card.
      const onlyAdded = facts.nonTest.length === 0 && facts.removed.length === 0 && facts.ambiguous.length === 0;
      if (!facts.ok && !(context.planChangedSinceTests && onlyAdded)) return headMoved(`the recorded tests commit no longer passes its own check: ${problemsOf(facts).join("; ")}`);
      const addedSinceTests = facts.ok ? [] : facts.missing;
      return withStep(await implementSwept({ scenarioTests: testsOf(facts), scopeBase: testsCommit, testsFiles: protectedOf(read.nameStatus, facts), ...(facts.inline.length ? { inlineTests: facts.inline } : {}) }), { status: "committed", commit: testsCommit, resumed: true, ...checksNote, ...(addedSinceTests.length ? { addedSinceTests } : {}), ...(held.size ? { holdsToday: [...held].map((scenario) => ({ scenario, reason: "recorded by the tests step" })) } : {}), scenarioTests: testsOf(facts) });
    }
    if (context.resume) return implementSwept({});
    if (await deps.holdout(task.repoPath)) return withStep(await implementSwept({}), { status: "skipped", why: "holdout_cases" });

    const approved = context.approvals.findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
    const plan = Plan.safeParse(approved?.requested.plan);
    const escalate = async (where: string, base: string, problems: string[], redChecks?: { scenario: string; verdict: string }[], keep = false): Promise<StageResult> => {
      // Tests that are only not finished stay in the folder: the next run's writer adds to them.
      if (!keep) await deps.git.reset(where, base);
      return { outcome: "escalated", ...(writerUsage ? { usage: writerUsage } : {}), detail: { escalation: "other", reason: `the tests step could not make a tagged test that fails for the right reason for every scenario: ${problems.join("; ")}`, testsStep: { status: "failed", problems, ...(redChecks ? { redChecks } : {}) } } };
    };
    // A missing tag is sent back once, and again while fewer are missing; a red that is missing or wrong, twice.
    let tagMisses = 0;
    let lastMissing = Number.POSITIVE_INFINITY;
    let redMisses = 0;
    /** Scenarios the last round flagged: a round that flags fewer earns another, up to RED_ROUNDS_MAX. */
    let lastFlagged = Number.POSITIVE_INFINITY;
    let review: SendBack | undefined;
    let holdsToday: { scenario: string; reason: string }[] = [];
    // A red judged right once keeps its verdict while its test and its output are the same: a round sends the writer back as a whole, and
    // re-asking every scenario every round gave a slightly noisy judge enough draws to flag one it had accepted twice before.
    const accepted = new Set<string>();
    // A red that fails at a setup line is sent back once; the same scenario failing there again is accepted, and the step says so.
    const setupSent = new Set<string>();
    const setupRed = new Set<string>();
    for (;;) {
      const round = await budgeted();
      if (!round) return { ...spentResult(), ...(writerUsage ? { usage: writerUsage } : {}) };
      // The machine decides which scenarios it checks itself: the writer is not shown them, and is told their ids (FT-002).
      const noTest = [...commandChecks, ...browserChecks];
      const written = await deps.runWriter(round, { ...(review ? { plan: reviewContext(review) } : {}), ...(noTest.length ? { noTestScenarios: noTest, machineChecks: noTest } : {}) });
      writerUsage = addUsage(writerUsage, written.usage);
      // A writer that stops after an earlier round passed leaves that round's staged files in the folder, on purpose: the next run's writer adds to them, and a reset would lose a round that cost money.
      // The clean-up steps (install, prepare) read the folder's state before they run, so the staged files do not break them.
      if (written.outcome !== "pass") return withUsage(written, writerUsage);
      const where = written.workspace?.worktreePath ?? worktree;
      if (!where) return { outcome: "fail", detail: { error: "the tests step has no worktree to read" } };
      // The commit the run started from, read by the host before the container ran: the writer's changes are read against it, and a HEAD the container moved is refused.
      const base = written.run?.inputCommit;
      if (!base) return { outcome: "fail", detail: { error: "the tests step does not know the commit the writer started from" } };
      if ((await deps.git.head(where)) !== base) {
        const commitProblem = "the writer made a commit: it writes files only, the machine makes the commit";
        review = { fixes: ["You made a commit. Do not commit: the machine commits."], outcomes: [] };
        if (tagMisses >= 1) return escalate(where, base, [commitProblem]);
        await deps.git.reset(where, base);
        tagMisses += 1;
        continue;
      }
      // The commit is made on the branch the host chose for the run: a container that switched the worktree to another branch gets nothing committed.
      if (written.workspace?.branch && (await deps.git.branch(where)) !== written.workspace.branch) return headMoved("the worktree is not on the task's branch: the branch was moved");
      const pending = await deps.git.pending(where, base);
      // What the writer says already holds before the change (with its reason) gets no red: no test can fail for it yet. Verify judges it later.
      // A round answers for what it changed: what an earlier one said holds stays said, until a test is tagged for it.
      const said = new Map([...holdsToday, ...holdsTodayOf(written.detail?.answer, scenarios)].map((h) => [h.scenario, h]));
      const taggedNow = scenarioTags({ ...pending, scenarios, planned: touchpoints }).tagged;
      holdsToday = [...said.values()].filter((h) => !(h.scenario in taggedNow));
      const required = scenarios.filter((s) => !holdsToday.some((h) => h.scenario === s.id));
      const facts = scenarioTags({ ...pending, scenarios: required, planned: touchpoints });
      if (!facts.ok) {
        const tagProblems = problemsOf(facts);
        review = { fixes: fixesOf(facts), outcomes: [] };
        // Another round while each leaves fewer scenarios untested than the one before (a 50-scenario card adds some each round), once otherwise.
        const fewer = facts.missing.length < lastMissing;
        lastMissing = facts.missing.length;
        if (tagMisses >= TAG_ROUNDS_MAX || (tagMisses >= 1 && !fewer)) return escalate(where, base, tagProblems, undefined, facts.nonTest.length === 0 && facts.removed.length === 0);
        tagMisses += 1;
        continue;
      }
      const reds = redsOf(written.detail?.scenarioReds);
      // One run of the tagged files for the round: the judge reads the runner's own lines, not the writer's account of them.
      const taggedFiles = [...new Set(Object.values(facts.tagged))];
      let ran = deps.runTagged && taggedFiles.length > 0 ? await deps.runTagged(round, where, taggedFiles).catch(() => null) : null;
      // One error in every scenario's lines is the run's fault (a setup file a narrowed run skips), not the tests': the writer's own report is read instead.
      if (ran && deps.readSource) {
        const read = await Promise.all(required.map(async (s) => {
          const file = facts.tagged[s.id!];
          const source = file ? await deps.readSource!(where, file).catch(() => null) : null;
          return file && source ? { id: s.id!, file, source } : null;
        }));
        const shared = read.every((r) => r !== null) ? commonModeFailure(ran.text, read as Array<NonNullable<(typeof read)[number]>>) : null;
        if (shared) {
          await context.note?.(`The machine's run of the tagged tests is not used: every scenario fails with the same error, "${safe(shared).slice(0, 200)}". The check may need a \`narrow\` command in luna.yaml.`);
          ran = null;
        }
      }
      // Two at a time, as the machine runs pack calls (PACK_RUNS_MAX): all at once overflowed its queue, and the overflow came back as skipped.
      const judged = await inTurns(
        required,
        RED_JUDGES_AT_ONCE,
        async (s) => {
          const id = s.id!;
          const output = reds[id];
          if (output === undefined) return { id, verdict: "missing", problems: [`${id}: no red reported; run its test and report the failing output with scenario_red`], fixes: [`${id}: no red reported. Run its test and report the failure with \`scenario_red\`.`], outcomes: [] };
          // A summary of the failure ("./testing/harness missing (lambda not built)") is no output: neither the machine nor the judge can read it.
          if (!RUNNER_LINE.test(output)) {
            const summary = `${id}: the reported red is a summary, not the runner's own lines; run the test and paste the runner's own error lines with their file paths`;
            return { id, verdict: "summary", problems: [summary], fixes: [summary], outcomes: [] };
          }
          const file = facts.tagged[id];
          const source = file && deps.readSource ? await deps.readSource(where, file).catch(() => null) : null;
          const scenario = { id, title: s.title, then: s.then ?? null };
          if (ran && file && source && testPassedInRun(ran.text, file, source, id)) {
            await context.emit?.("scenario.red_check", { scenario: id, verdict: "flag", asked: 0, flagged: 0, testRead: true, outputSource: "machine", problems: [NOT_TAUTOLOGICAL_PROBLEM.slice(0, 200)] });
            return { id, verdict: "flag", problems: [redReviewLine(scenario, NOT_TAUTOLOGICAL_PROBLEM)], fixes: [redReviewFix(scenario, NOT_TAUTOLOGICAL_PROBLEM)], outcomes: redReviewOutcome(scenario, NOT_TAUTOLOGICAL_PROBLEM) ?? [] };
          }
          const machineLines = ran && file && source ? machineRedLines(ran.text, file, source, id) : null;
          const shown = machineLines ?? output;
          const site = file && source ? redSite(machineLines ? ran!.text : output, file, source, id) : undefined;
          const excerpt = file && deps.readTest ? await deps.readTest(where, file, id).catch(() => null) : null;
          const numbered = source ? numberedExcerpt(source, id, site?.line ?? undefined) : null;
          const test = numbered ?? excerpt;
          const check: CheckContext = {
            kind: "red",
            scenario: { id, title: s.title, given: s.given ?? null, when: s.when ?? null, then: s.then ?? null, approach: s.approach },
            exists: id in facts.tagged,
            output: shown,
            ...(test ? { test } : {}),
            ...(file ? testFacts(file, commands) : {}),
            ...(site?.line ? { failingLine: site.line } : {}),
            touchpoints,
            outputSource: machineLines ? "machine" : "writer",
          };
          const same = `${id}\u0000${test ?? ""}\u0000${shown}`;
          if (accepted.has(same)) {
            await context.emit?.("scenario.red_check", { scenario: id, verdict: "proceed", asked: 0, flagged: 0, testRead: test !== null, kept: true });
            return { id, verdict: "proceed", problems: [], fixes: [], outcomes: [] };
          }
          // New code's test cannot import what the plan creates yet: a missing module the plan names is the right reason, so that question is
          // waived (red_check reads an import error as a wrong reason, and a card that adds a lambda failed every scenario on it). Whether the
          // test would pass without the behaviour is still asked.
          const planned = plannedMissingModule(shown, touchpoints, file);
          const vote = await voteRed(deps.judgeRed, check, task.repoPath, planned !== null ? ["right_reason"] : undefined);
          if (vote.verdict === "proceed") accepted.add(same);
          const failsAt = vote.askings.at(-1)?.failsAt;
          // The setup send-back is made once: a second red at a setup line, flagged for nothing else, is accepted.
          const setupNow = site?.kind === "setup" || vote.askings.some((a) => a.failsAt === "setup_needs_change");
          const setupOnly = vote.verdict === "flag" && vote.problems.length > 0 && vote.problems.every((p) => p === RIGHT_REASON_PROBLEM);
          const acceptedSetup = setupOnly && setupNow && setupSent.has(id);
          if (acceptedSetup) setupRed.add(id);
          else if (setupOnly && setupNow) setupSent.add(id);
          const verdict = acceptedSetup ? "proceed" : vote.verdict;
          if (verdict === "proceed" || vote.verdict === "skipped") redRecords.set(id, vote.askings.flatMap((a) => (a.recordId ? [a.recordId] : [])));
          // The task's events say what each scenario's judge said, so an escalation is never only a sentence.
          await context.emit?.("scenario.red_check", { scenario: id, verdict, asked: vote.askings.length, flagged: vote.askings.filter((a) => a.flagged).length, testRead: test !== null, outputSource: check.outputSource, ...(site ? { site: { kind: site.kind, line: site.line } } : {}), ...(failsAt ? { failsAt } : {}), ...(planned !== null ? { planned } : {}), ...(acceptedSetup ? { setupRed: true } : {}), ...(!acceptedSetup && vote.problems.length ? { problems: vote.problems.map((p) => safe(p).slice(0, 200)) } : {}) });
          if (vote.split) await context.emit?.("red_check.split", { scenario: id });
          if (acceptedSetup) return { id, verdict, problems: [], fixes: [], outcomes: [] };
          // The writer is told what to change: the outcome to assert, or the fixture to write, not only the judge's words. A setup that needs the change is told as a setup.
          const shownSite = site && site.kind !== "setup" && failsAt === "setup_needs_change" && site.line ? { line: site.line, kind: "setup" as const } : site;
          const flagged = vote.problems.map((p) => safe(p).slice(0, 400));
          return {
            id,
            verdict,
            problems: flagged.map((p) => redReviewLine(scenario, p, shown, shownSite)),
            fixes: flagged.map((p) => redReviewFix(scenario, p, shown, shownSite)),
            outcomes: flagged.flatMap((p) => redReviewOutcome(scenario, p, shownSite, shown) ?? []),
          };
        },
      );
      const problems = judged.flatMap((j) => j.problems);
      if (problems.length > 0) {
        review = { fixes: judged.flatMap((j) => j.fixes), outcomes: judged.flatMap((j) => j.outcomes) };
        // Three rounds, and more while each flags fewer scenarios than the one before (a 30-scenario card fixes a few each round).
        const flaggedNow = judged.filter((j) => j.problems.length > 0).length;
        const progressing = flaggedNow < lastFlagged;
        lastFlagged = flaggedNow;
        if (redMisses >= RED_ROUNDS_MAX - 1 || (redMisses >= 2 && !progressing)) return escalate(where, base, problems, judged.map((j) => ({ scenario: j.id, verdict: j.verdict })));
        redMisses += 1;
        continue;
      }
      for (const j of judged) await context.emit?.("scenario.red", { scenario: j.id });
      const sha = await deps.git.commit(where, subject, `plan version ${plan.success ? plan.data.version : 2}`);
      await deps.checkpoint(context, where, "red").catch(() => {});
      const result = await implementSwept({ scenarioTests: testsOf(facts), scopeBase: sha, testsFiles: protectedOf(pending.nameStatus, facts), ...(facts.inline.length ? { inlineTests: facts.inline } : {}) });
      const skipped = judged.some((j) => j.verdict === "skipped");
      return withStep(result, { status: "committed", commit: sha, ...checksNote, ...(holdsToday.length ? { holdsToday } : {}), tests: Object.keys(facts.tagged).length, scenarioTests: testsOf(facts).map((t) => (setupRed.has(t.scenario) ? { ...t, setupRed: true } : t)), ...(skipped ? { redCheck: "skipped" } : {}) });
    }
  };
}

/** How many scenarios' red_check run at once: the machine's pack calls run two at a time. */
const RED_JUDGES_AT_ONCE = 2;
/** Writer rounds when every round flags fewer scenarios than the last; three when one does not. */
const RED_ROUNDS_MAX = 5;
/** Times a writer is sent back for scenarios with no test, while each time fewer are left. */
const TAG_ROUNDS_MAX = 6;
/** What a runner's failure prints, in any common runner: a summary the writer wrote has none of it. */
const RUNNER_LINE = /error|fail|expected|assert|panic|traceback|exception|cannot|not found|no such|undefined|exit(?:ed)? (?:with )?(?:code|status)|✗|×|✕|thrown|timed? ?out|!==|===|!=|does not match|does not (?:equal|contain|include)|to (?:be|equal|match|contain|have)|received|actual|deepStrictEqual|not ok/i;

/** `work` over `items`, at most `width` at a time, results in the items' order. */
async function inTurns<T, R>(items: readonly T[], width: number, work: (item: T) => Promise<R>): Promise<R[]> {
  const results: R[] = new Array(items.length);
  let next = 0;
  const lane = async () => {
    while (next < items.length) {
      const at = next++;
      results[at] = await work(items[at]!);
    }
  };
  await Promise.all(Array.from({ length: Math.min(width, items.length) }, lane));
  return results;
}

/** The writer's `holdsToday`: scenarios of the step's own list, each with a reason. */
function holdsTodayOf(answer: unknown, scenarios: readonly { id?: string }[]): { scenario: string; reason: string }[] {
  const listed = (answer as { holdsToday?: unknown } | null | undefined)?.holdsToday;
  if (!Array.isArray(listed)) return [];
  const ids = new Set(scenarios.map((s) => s.id).filter(Boolean));
  return listed
    .filter((h): h is { scenario: string; reason: string } => typeof h?.scenario === "string" && typeof h?.reason === "string" && h.reason.trim() !== "" && ids.has(h.scenario))
    .map((h) => ({ scenario: h.scenario, reason: safe(h.reason).slice(0, 300) }));
}

const withUsage = (result: StageResult, usage: StageResult["usage"]): StageResult => (usage ? { ...result, usage } : result);

const redsOf = (value: unknown): Record<string, string> =>
  value && typeof value === "object" && !Array.isArray(value) ? Object.fromEntries(Object.entries(value).filter((e): e is [string, string] => typeof e[1] === "string")) : {};
