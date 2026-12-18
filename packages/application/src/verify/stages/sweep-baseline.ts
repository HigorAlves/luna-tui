// The regression sweep's failing checks, asked again on the base: what fails there the same way is the repository's own, not the change's,
// and does not block Build (DISC-53: develop's lint has 24 errors in files the card never touched, and lambdas it never touched fail their
// unit tests in the sandbox). A check is the base's only when every failing line the card shows is in the base's output too; a line only the
// card has keeps the check the card's, so a lint error in the card's own file never hides behind a red base.
import type { CheckSpec } from "@hardness/contracts";

import { BASE_OUTPUT_CAP, type BaseAnswerCache, baseAnswerKey, isSteadyCheck, stillFresh } from "@hardness/domain/verify";
import { checkCommand, failingTestFiles, failingTestsOf, isTestOutcomeLine, missingToolIn, missingToolNote, narrowedArgv, testsAgainstBase } from "@hardness/domain/verify";
import { type LatestDefaultDeps, type Moved, onLatestDefault } from "@application/shared/latest-default.ts";

import { ANSI, FAILING_LINE, LOGGED_LINE, placeOf, type SweepOutcome } from "./sweep.ts";

/** A failing line as two runs can compare it: whitespace collapsed, durations and timings left out. */
const comparable = (line: string): string =>
  line
    .replace(/\s+/g, " ")
    .replace(/\b\d+(?:\.\d+)?\s?(?:ms|s|m)\b/g, "")
    .replace(/\bin\s+\d+(?:\.\d+)?\s?(?:ms|s)\b/g, "")
    // A measured value (a timing test's `expected 66.93116599999996 to be less than 50`) differs on every run; an exact number does not print so.
    .replace(/\b\d+\.\d{4,}\b/g, "#")
    // A runner's summary counts the tests that pass: a card that adds passing tests changes it, and the same failures stay the base's (DISCOVER-309:
    // `Tests 2 failed | 670 passed (672)` on the card, `667 passed (669)` on the base). The failed count is kept, so a new failure still shows.
    .replace(/\b\d+ (passed|skipped|todo|pending|total)\b/g, "# $1")
    .replace(/\b(passed|skipped|todo|pending) \(\d+\)/g, "$1 (#)")
    .replace(/\s+/g, " ")
    .trim();

/** The lines of an output that say what failed, each with the line above that names its file (`placeOf`), made comparable. */
export function failingLinesOf(text: string): string[] {
  const lines = text.replace(ANSI, "").split("\n");
  return lines.flatMap((line, i) => {
    if (!FAILING_LINE.test(line) || LOGGED_LINE.test(line)) return [];
    const place = placeOf(lines, i);
    return [place !== null ? `${comparable(lines[place]!)} | ${comparable(line)}` : comparable(line)];
  }).filter(Boolean);
}

/** The failing lines that are no test's outcome (a type error, a startup error, a package that exited): a test is compared by its name instead. */
const otherLinesOf = (text: string): string[] => failingLinesOf(text.split("\n").filter((l) => !isTestOutcomeLine(l)).join("\n"));

/** How many failures a runner's totals report (`Tests  2 failed`, `Tests: 2 failed`), summed over the packages a run printed. */
const reportedFailures = (text: string): number =>
  [...text.replace(ANSI, "").matchAll(/^.*\bTests?:?\s+(\d+) failed/gm)].reduce((sum, m) => sum + Number(m[1]), 0);

/** The card's failing tests against the base's, when both name tests and the card's names cover the failures its totals report; null otherwise (the text compare stays). */
export function quarantineAgainst(cardOutput: string, baseOutput: string): { quarantined: string[]; own: string[] } | null {
  const tests = testsAgainstBase(cardOutput, baseOutput);
  if (!tests) return null;
  return reportedFailures(cardOutput) > failingTestsOf(cardOutput).length ? null : tests;
}

/** Whether the card's failing check fails on the base the same way: the base failed, and every failing test of the card (or, with no test named, every failing line) is in the base's output. */
export function alsoOnBase(cardOutput: string, baseOutput: string): boolean {
  if (!baseOutput.trim()) return false;
  // A test is the base's by its name, whatever the run's counts, order or timings say; what is not a test's line is still compared as text.
  const tests = quarantineAgainst(cardOutput, baseOutput);
  if (tests) {
    if (tests.own.length > 0) return false;
    const base = new Set(otherLinesOf(baseOutput));
    return otherLinesOf(cardOutput).every((line) => base.has(line));
  }
  const base = new Set(failingLinesOf(baseOutput));
  const card = failingLinesOf(cardOutput);
  // No failing line to compare on the card: only an output the same as the base's, timings aside, is the base's.
  if (card.length === 0) {
    const whole = (text: string) => text.split("\n").map(comparable).filter(Boolean).join("\n");
    return whole(cardOutput) !== "" && whole(cardOutput) === whole(baseOutput);
  }
  if (base.size === 0) return false;
  return card.every((line) => base.has(line));
}

/** The failing lines of an output that none of the others has, each once, as they were printed with the line that names their file. */
export function failingLinesOnlyIn(output: string, others: readonly string[]): string[] {
  const known = new Set(others.flatMap(failingLinesOf));
  return [...new Set(failingLinesOf(output))].filter((line) => !known.has(line));
}

export interface SweepBaselineDeps {
  /** The commit the change is measured from; null when unknown. */
  base: () => Promise<string | null>;
  clone: (sha: string) => Promise<{ path: string }>;
  remove: (path: string) => Promise<void>;
  /** Runs the checks in a folder (the machine installs there first), as the sweep runs them. */
  run: (commands: ReturnType<typeof checkCommand>[], cwd: string) => Promise<{ reports: Array<{ name: string; ok: boolean; tail: string }>; ended?: Record<string, { text: string }> }>;
  /** The repository's checks, to find each failing one's command by name. */
  checks: readonly CheckSpec[];
  /** What the base answered before, kept on the machine's disk and shared with Verify's comparison: a check answered there is not run again, and with every check answered no clone is made. */
  answers?: {
    cache: BaseAnswerCache;
    /** The image the checks run in, part of the question. */
    image?: string;
    /** Each answer's source, for the stage's events: `hit` when it was kept, `miss` when the base was asked. */
    onAnswer?: (answer: { check: string; base: string; result: "hit" | "miss"; red: boolean }) => void;
  };
}

/** A check cut short by its budget says nothing about the base. */
const CUT_SHORT = /the checks budget ran out/;
/** A check a signal stopped (exit 129 and over: a hang-up, an interrupt, a kill) says nothing about the base either: turbo stops every package after
 *  the one that died, so the failing lines it would show never ran (DISCOVER-309: lambdas-auth exited 129, and the base "failed" with no sshKeyUtils line). */
const SIGNALLED = /exited \((?:129|1[3-9]\d|2\d\d)\)/;

/** The sweep's outcome once its failing checks were asked on the base: those failing there the same way are noted in `redOnBase` and leave
 *  `failed`. Anything that cannot be asked (no base, no clone, a run that throws) leaves the outcome as it was. */
export async function confirmOnBase(swept: SweepOutcome, deps: SweepBaselineDeps): Promise<SweepOutcome & { redOnBase?: string[]; base?: string; baseRed?: string[] }> {
  // The whole outputs are only for this comparison: what Build is handed and what is remembered carries the tails.
  const { outputs, ...outcome } = swept;
  const whole = (f: { name: string; tail: string }) => outputs?.[f.name] ?? f.tail;
  if (outcome.status !== "failed" || outcome.failed.length === 0 || outcome.escalated || outcome.aborted) return outcome;
  const specs = outcome.failed.map((f) => deps.checks.find((c) => c.name === f.name)).filter((c): c is CheckSpec => c !== undefined);
  if (specs.length === 0) return outcome;
  const base = await deps.base().catch(() => null);
  if (!base) return outcome;
  let clone: { path: string } | null = null;
  try {
    const commands = specs.map(checkCommand);
    const keyOf = (c: ReturnType<typeof checkCommand>) => baseAnswerKey({ commit: base, ...(deps.answers?.image ? { image: deps.answers.image } : {}), name: c.name, command: c.argv.join(" "), files: [] });
    // What the base answered already, from the store: those checks are not run again.
    const reports: Array<{ name: string; ok: boolean; tail: string }> = [];
    const toRun: typeof commands = [];
    for (const c of commands) {
      const kept = deps.answers ? await deps.answers.cache.get(keyOf(c)) : undefined;
      // An answer kept from a stopped run is no answer: the base is asked again.
      if (deps.answers && stillFresh(kept) && !(kept.red && SIGNALLED.test(kept.output ?? ""))) {
        reports.push({ name: c.name, ok: !kept.red, tail: kept.output ?? "" });
        deps.answers.onAnswer?.({ check: c.name, base, result: "hit", red: kept.red });
      } else toRun.push(c);
    }
    if (toRun.length > 0) {
      clone = await deps.clone(base);
      let asked = await deps.run(toRun, clone.path);
      const textOf = (r: { name: string; tail: string }) => asked.ended?.[r.name]?.text || r.tail;
      // A check a signal stopped is run once more; a second stop leaves it unanswered.
      const stopped = toRun.filter((c) => asked.reports.some((r) => r.name === c.name && !r.ok && SIGNALLED.test(textOf(r))));
      if (stopped.length > 0) {
        const again = await deps.run(stopped, clone.path);
        const ended = { ...asked.ended };
        for (const c of stopped) delete ended[c.name];
        asked = { reports: asked.reports.map((r) => again.reports.find((x) => x.name === r.name) ?? r), ended: { ...ended, ...again.ended } };
      }
      for (const report of asked.reports) {
        // The whole output, not the report's shortened tail: Verify reads the kept answer as the whole, and a line the tail left out would read as
        // the card's own (two of the base's lint errors did).
        const output = textOf(report).slice(-BASE_OUTPUT_CAP);
        if (!report.ok && SIGNALLED.test(output)) continue;
        reports.push({ ...report, tail: output });
        const c = toRun.find((x) => x.name === report.name);
        if (!deps.answers || !c || CUT_SHORT.test(report.tail)) continue;
        await deps.answers.cache.set(keyOf(c), { red: !report.ok, at: Date.now(), ...(isSteadyCheck(c.name, c.argv) ? { steady: true } : {}), ...(report.ok ? {} : { output }) });
        deps.answers.onAnswer?.({ check: c.name, base, result: "miss", red: !report.ok });
      }
    }
    const ran = { reports };
    // One base run is one sample of a whole suite: which package failed first, or what a hang-up cut, changes what it names. A test the card
    // fails and the base's answer does not name is asked again alone on the base before it is called the card's.
    for (const f of outcome.failed) {
      const there = ran.reports.find((r) => r.name === f.name);
      const c = commands.find((x) => x.name === f.name);
      if (!there || there.ok || !c) continue;
      const named = new Set(failingTestsOf(there.tail));
      if (!failingTestsOf(whole(f)).some((t) => !named.has(t))) continue;
      const narrowed = narrowedArgv(c.argv, failingTestFiles(whole(f)));
      if (!narrowed) continue;
      clone ??= await deps.clone(base);
      const again = await deps.run([{ ...c, argv: narrowed }], clone.path);
      const report = again.reports.find((r) => r.name === c.name);
      const text = report && !report.ok ? (again.ended?.[c.name]?.text || report.tail).slice(-BASE_OUTPUT_CAP) : "";
      if (text && !SIGNALLED.test(text) && !CUT_SHORT.test(report!.tail)) there.tail = `${there.tail}\n${text}`;
    }
    // Every failing check the base fails too, excused or not: a base that is red itself may be out of date (rebaseWhenBaseRed).
    const baseRed = outcome.failed.filter((f) => ran.reports.some((r) => r.name === f.name && !r.ok)).map((f) => f.name);
    const red = outcome.failed.filter((f) => {
      const there = ran.reports.find((r) => r.name === f.name);
      return there !== undefined && !there.ok && alsoOnBase(whole(f), there.tail);
    }).map((f) => f.name);
    // The tests of an excused check, and of a check that is the card's for other tests: shown once, so a person sees what was set aside.
    const quarantined = outcome.failed.flatMap((f) => {
      const there = ran.reports.find((r) => r.name === f.name);
      const tests = there && !there.ok ? quarantineAgainst(whole(f), there.tail)?.quarantined : undefined;
      return tests?.length ? [{ check: f.name, tests }] : [];
    });
    // A tool the base's run could not find is the repository's image: the card cannot mend it, and a person must.
    const missing = outcome.failed.flatMap((f) => {
      const there = ran.reports.find((r) => r.name === f.name);
      const found = there && !there.ok ? missingToolIn(there.tail) : null;
      return found ? [missingToolNote(f.name, found.tool)] : [];
    });
    // A check red on the base too, with lines only the change has: Build gets those lines last (its input keeps the end), so it fixes its own
    // and leaves the repository's (DISC-53: the full lint list mixed develop's errors with the card's, inviting a repo-wide reformat).
    const marked = outcome.failed.filter((f) => !red.includes(f.name)).map((f) => {
      const there = ran.reports.find((r) => r.name === f.name);
      if (!there || there.ok) return f;
      const onBase = new Set(failingLinesOf(there.tail));
      const tests = quarantineAgainst(whole(f), there.tail);
      // With the tests named, the card's own are those on the card alone, and its other lines are the ones the base lacks.
      const own = tests ? [...tests.own, ...otherLinesOf(whole(f)).filter((line) => !new Set(otherLinesOf(there.tail)).has(line))] : failingLinesOf(whole(f)).filter((line) => !onBase.has(line));
      if (own.length === 0) return f;
      return { ...f, own: [...new Set(own)], base: base.slice(0, 8) };
    });
    const quarantine = quarantined.length ? { quarantined } : {};
    if (red.length === 0) return { ...outcome, failed: marked, ...(missing.length ? { note: [outcome.note, ...missing].filter(Boolean).join("; ") } : {}), ...(baseRed.length ? { baseRed } : {}), ...quarantine };
    const failed = marked;
    const set = quarantined.filter((q) => red.includes(q.check));
    const note = [`already failing on the base (${base.slice(0, 8)}) the same way, so not the change's: ${red.join(", ")}`, ...set.map((q) => `quarantined in ${q.check}: ${q.tests.join(", ")}`), ...missing].join("; ");
    return { ...outcome, failed, status: failed.length > 0 ? "failed" : "passed", note: outcome.note ? `${outcome.note}; ${note}` : note, redOnBase: red, base, ...(baseRed.length ? { baseRed } : {}), ...quarantine };
  } catch {
    return outcome;
  } finally {
    if (clone) await deps.remove(clone.path).catch(() => {});
  }
}

export interface RebaseOnRedBaseDeps extends LatestDefaultDeps {
  /** The card: what was tried is kept per card and default-branch commit. */
  card: string;
  /** `card:tip` pairs already tried, so a card never loops on the same default-branch commit. */
  tried: Set<string>;
}

/** A sweep check that fails on the card's base too may fail there only because the base is old: DISCOVER-300 started on a develop from before the
 *  fix that lets its database tests run in the sandbox, so its own new tests could never pass. When the default branch has moved past the base,
 *  the card's own commits are replayed onto it once (a clean rebase, nothing on a conflict or uncommitted work), and the caller sweeps again from
 *  there. Null means nothing changed: today's behaviour. */
export async function rebaseWhenBaseRed(
  input: { baseRed?: readonly string[]; hasTestsCommit: boolean },
  deps: RebaseOnRedBaseDeps,
): Promise<Moved | null> {
  if (!input.baseRed?.length) return null;
  // Each default-branch commit is tried once per card, so a card never loops on the same one.
  const probe = async () => {
    const probed = await deps.probe();
    if (!probed) return null;
    const key = `${deps.card}:${probed.tip}`;
    if (deps.tried.has(key)) return null;
    deps.tried.add(key);
    return probed;
  };
  const outcome = await onLatestDefault({ hasTestsCommit: input.hasTestsCommit }, { ...deps, probe });
  return outcome && "moved" in outcome ? outcome.moved : null;
}
