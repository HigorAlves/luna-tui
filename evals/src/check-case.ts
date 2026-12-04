// `pnpm eval check-case`: the golden self-test of a case, with no model. For each leg (right, base, wrong) it builds the case's repository
// exactly as a run would, plays the leg's change as the agent would (play-agent.ts), fakes the run's StageOutput from the leg's answer,
// and grades it with the functions a model run uses: the schema, the answer checks, the facts, the repository checks.
//
// The rules: `right` passes the schema and every check; `base` (the untouched repository with the right answer) fails at least one
// repository check whenever `right` changes something; `wrong` fails at least one check; every case has a failing leg. A check that
// could not run (exit 126/127, a timeout), a patch that does not apply or a file ref that is missing makes the case misbehave in any leg.
import { cpSync, existsSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { type PackId, PACKS, StageOutcome, StageOutput } from "@hardness/contracts";
import { z } from "zod";

import { type EvalCase, FIXTURE_PREFIX, diffsAsked, resolveCase } from "./cases.ts";
import { type CheckResult, isRepoCheck } from "./expect.ts";
import { caseResult, gradeAnswer } from "./grade.ts";
import { playAgent } from "./play-agent.ts";
import { collectFacts, readDiff } from "./repo-facts.ts";
import { gradeRepo } from "./repo-grade.ts";
import { substitute } from "./repo-spec.ts";
import { type RunCheckDeps } from "./run-check.ts";
import { CHECKOUT_PACKS, prepareWorkspace } from "./workspace.ts";

export const LEGS = ["right", "base", "wrong"] as const;
export type Leg = (typeof LEGS)[number];

/** golden/<leg>/meta.json: whether the change is committed (default: true for the packs that commit, false otherwise), the commit's message, the outcome the faked run reports (default: expect.json's, else pass). */
export const LegMeta = z.object({
  commit: z.boolean().optional(),
  message: z.string().min(1).optional(),
  outcome: StageOutcome.optional(),
});
export type LegMeta = z.infer<typeof LegMeta>;

/** The packs whose runs commit their change: the self-test commits a leg's patch for them unless meta.json says otherwise. */
const COMMITTING: ReadonlySet<PackId> = new Set<PackId>(["implementing", "verifying", "addressing"]);

export interface LegReport {
  leg: Leg;
  /** The leg was not there to run (no golden/wrong). */
  absent?: true;
  schema: CheckResult;
  checks: CheckResult[];
  /** Repository checks only: what `base` must fail. */
  repoFailed: number;
  failed: number;
  /** Reasons the case is broken that this leg showed (a check that could not run, a patch that does not apply...). */
  broken: string[];
}

export interface CaseReport {
  pack: PackId;
  id: string;
  legs: LegReport[];
  problems: string[];
  ok: boolean;
}

const readJson = (path: string): unknown => JSON.parse(readFileSync(path, "utf8"));
const BROKEN = [/could not run/, /does not apply/, /no such file/, /leaves (the fixture|the case)/, /no command/, /not graded/];

/** A StageOutput as a run would leave it, around a leg's answer. */
export function fakeOutput(answer: Record<string, unknown>, outcome: StageOutcome, commit: string | null): StageOutput {
  return StageOutput.parse({ schema: 3, ok: true, outcome, summary: typeof answer.summary === "string" ? answer.summary : "", answer, needsInput: null, requested: [], findings: [], artifacts: [], slices: { done: 0, total: 0 }, commit, usage: { turns: 0, costUsd: null, durationMs: 0, model: "check-case" }, error: null, rateLimited: false, resetsAt: null });
}

/** Runs one leg in a fresh folder; `null` when the leg's folder is not there. */
async function runLeg(evalCase: EvalCase, leg: Leg, options: { root: string; run: RunCheckDeps | null; keep: boolean }): Promise<LegReport | null> {
  const golden = join(evalCase.caseDir!, "golden");
  const source = leg === "base" ? join(golden, "right") : join(golden, leg);
  if (!existsSync(join(source, "answer.json"))) return null;
  const meta = existsSync(join(source, "meta.json")) ? LegMeta.parse(readJson(join(source, "meta.json"))) : {};
  const runDir = realpathSync(mkdtempSync(join(tmpdir(), `luna-check-case-${evalCase.id}-${leg}-`)));
  const broken: string[] = [];
  try {
    const fixtureDir = join(options.root, evalCase.input.task.repoPath);
    const ws = await prepareWorkspace({ root: options.root, repoPath: evalCase.input.task.repoPath, branch: evalCase.input.task.branch, spec: evalCase.repo, caseDir: evalCase.caseDir!, runDir, mode: CHECKOUT_PACKS.has(evalCase.pack) ? "checkout" : "workspace" });
    const diffs: Record<string, string> = {};
    for (const d of diffsAsked(evalCase)) diffs[`${d.from}..${d.to}`] = await readDiff(ws, ws.commits[d.from]!, ws.commits[d.to]!);
    const resolved = resolveCase(evalCase, { commits: ws.commits, diffs });
    if (leg !== "base" && ws.mode === "workspace") {
      const patch = join(source, "change.patch");
      await playAgent({ work: ws.work, runDir, patch: existsSync(patch) ? patch : null, commit: meta.commit ?? COMMITTING.has(evalCase.pack), message: meta.message ?? "eval: the golden change" });
    }
    if (leg !== "base" && existsSync(join(source, "out"))) cpSync(join(source, "out"), join(runDir, "out"), { recursive: true, verbatimSymlinks: true });
    const facts = await collectFacts(ws, { runDir, checks: resolved.expect.checks.filter(isRepoCheck) });
    broken.push(...facts.notes);
    const answer = substitute(readJson(join(source, "answer.json")), { commits: facts.commits }) as Record<string, unknown>;
    const outcome = meta.outcome ?? resolved.expect.outcome ?? "pass";
    const run = { id: evalCase.id, output: fakeOutput(answer, outcome, facts.commits.tip === ws.commits.start ? null : (facts.commits.tip ?? null)), error: null, wallMs: 0 };
    const repoChecks = await gradeRepo(resolved, ws, facts, answer, { fixtureDir, run: options.run });
    const result = caseResult(resolved.pack, resolved.expect, run, null, repoChecks);
    const graded = gradeAnswer(resolved.pack, resolved.expect, run);
    for (const c of result.checks) if (!c.skipped && c.detail && BROKEN.some((re) => re.test(c.detail!))) broken.push(`${c.check}: ${c.detail}`);
    const counted = result.checks.filter((c) => !c.skipped);
    return { leg, schema: graded.schema, checks: result.checks, repoFailed: repoChecks.filter((c) => !c.pass && !c.skipped).length, failed: counted.filter((c) => !c.pass).length + (graded.schema.pass ? 0 : 1), broken };
  } catch (error) {
    return { leg, schema: { check: "the leg ran", pass: false, detail: (error as Error).message }, checks: [], repoFailed: 0, failed: 1, broken: [(error as Error).message] };
  } finally {
    if (!options.keep) rmSync(runDir, { recursive: true, force: true });
  }
}

/** The self-test of one case over the legs asked. */
export async function checkCase(evalCase: EvalCase, legs: readonly Leg[], options: { root: string; run: RunCheckDeps | null; keep?: boolean }): Promise<CaseReport> {
  const problems: string[] = [];
  const report = (legsRun: LegReport[]): CaseReport => ({ pack: evalCase.pack, id: evalCase.id, legs: legsRun, problems, ok: problems.length === 0 });
  if (!evalCase.caseDir || !existsSync(join(evalCase.caseDir, "golden"))) {
    if (evalCase.expect.checks.some(isRepoCheck)) problems.push("it has repository checks but no golden/ legs to prove them");
    return report([]);
  }
  if (!evalCase.input.task.repoPath.startsWith(FIXTURE_PREFIX)) problems.push("golden legs need a fixture repoPath");
  if (!existsSync(join(evalCase.caseDir, "golden", "right", "answer.json"))) problems.push("golden/right/answer.json is missing");
  if (problems.length > 0) return report([]);
  const ran: LegReport[] = [];
  for (const leg of legs) {
    const one = await runLeg(evalCase, leg, { root: options.root, run: options.run, keep: options.keep ?? false });
    if (one) ran.push(one);
    else ran.push({ leg, absent: true, schema: { check: "", pass: true, detail: null }, checks: [], repoFailed: 0, failed: 0, broken: [] });
  }
  const changes = existsSync(join(evalCase.caseDir, "golden", "right", "change.patch")) || existsSync(join(evalCase.caseDir, "golden", "right", "out"));
  for (const one of ran) {
    for (const why of one.broken) problems.push(`${one.leg}: ${why}`);
    if (one.absent) continue;
    if (one.leg === "right" && one.failed > 0) problems.push(`right fails ${one.failed} check(s): ${[...(one.schema.pass ? [] : [one.schema]), ...one.checks.filter((c) => !c.pass && !c.skipped)].map((c) => `${c.check} (${c.detail})`).join("; ")}`);
    if (one.leg === "base" && changes && one.repoFailed === 0) problems.push("base passes every repository check: the checks do not see the change right makes");
    if (one.leg === "wrong" && one.failed === 0) problems.push("wrong passes every check: no check catches it");
  }
  // Every case needs a leg that fails: base when right changes something, else wrong.
  const wrongLeg = existsSync(join(evalCase.caseDir, "golden", "wrong", "answer.json"));
  if (!changes && !wrongLeg) problems.push("right changes nothing, so the case needs golden/wrong/ to show a failing leg");
  return report(ran);
}

/** The report as lines for a person. */
export function formatCaseReport(r: CaseReport): string {
  const lines = [`${r.ok ? "OK  " : "BAD "} ${r.pack}/${r.id}`];
  for (const leg of r.legs) {
    if (leg.absent) {
      lines.push(`  ${leg.leg}: (no golden/${leg.leg})`);
      continue;
    }
    lines.push(`  ${leg.leg}: ${leg.failed === 0 ? "all checks pass" : `${leg.failed} failed`}${leg.leg === "base" ? ` (${leg.repoFailed} repository check(s) failed)` : ""}`);
    for (const c of [leg.schema, ...leg.checks]) lines.push(`    ${c.skipped ? "skip" : c.pass ? "pass" : "FAIL"}  ${c.check}${c.pass || c.skipped ? "" : ` · ${c.detail}`}`);
  }
  for (const p of r.problems) lines.push(`  problem: ${p}`);
  return lines.join("\n");
}

/** The packs whose cases have golden legs, for a run with no --pack. */
export function packsWithGolden(evalsDir: string): PackId[] {
  return (Object.keys(PACKS) as PackId[]).filter((pack) => {
    const dir = join(evalsDir, pack, "cases");
    if (!existsSync(dir)) return false;
    try {
      return readdirSync(dir).some((id) => existsSync(join(dir, id, "golden")));
    } catch {
      return false;
    }
  });
}
