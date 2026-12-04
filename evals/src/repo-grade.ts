// The repository half of grading one case: every repository check of expect.json over the facts the run left (repo-facts.ts),
// `run` checks and the locked-test replay in the stage image (run-check.ts), in the case's order. Without a sandbox (the self-test's
// --no-docker) those two are reported as skipped, never as a pass.
import { type CheckResult, type RepoCheck, describeCheck, isRepoCheck } from "./expect.ts";
import type { EvalCase } from "./cases.ts";
import { type RepoFacts, evaluateRepoCheck } from "./repo-checks.ts";
import { type RunCheckDeps, replayLocked, runRepoCheck } from "./run-check.ts";
import type { CaseWorkspace } from "./workspace.ts";

/** The scenario ids the case's input names (`context.testCases`): what `scenarioTags` asks a tag for. */
export const scenarioIdsOf = (evalCase: EvalCase): string[] => (evalCase.input.context.testCases ?? []).flatMap((c) => (typeof (c as { id?: unknown }).id === "string" ? [(c as { id: string }).id] : []));

const skipped = (check: RepoCheck): CheckResult => ({ check: describeCheck(check), pass: false, detail: "skipped: no docker", skipped: true });

/** Grades each repository check of the case, in order. `run` null: no sandbox, so `run` checks and a replay are skipped. */
export async function gradeRepo(evalCase: EvalCase, ws: CaseWorkspace, facts: RepoFacts, answer: unknown, options: { fixtureDir: string; run: RunCheckDeps | null }): Promise<CheckResult[]> {
  const checks = evalCase.expect.checks.filter(isRepoCheck);
  const context = { ws, facts, answer, caseDir: evalCase.caseDir ?? "", fixtureDir: options.fixtureDir };
  const scenarios = scenarioIdsOf(evalCase);
  const results: CheckResult[] = [];
  for (const check of checks) {
    if (check.kind === "run") {
      results.push(options.run ? await runRepoCheck(check, context, options.run) : skipped(check));
      continue;
    }
    if (check.kind === "accepted" && check.replay) {
      if (!options.run) {
        // Without a replay, accepted is graded strictly: a touched locked test fails it, and that failure is not trusted as the run's.
        const strict = evaluateRepoCheck(check, facts, { answer, scenarios, replay: null });
        results.push(strict.pass ? strict : skipped(check));
        continue;
      }
      const replay = await replayLocked(context, options.run);
      results.push(evaluateRepoCheck(check, facts, { answer, scenarios, replay }));
      continue;
    }
    results.push(evaluateRepoCheck(check, facts, { answer, scenarios }));
  }
  return results;
}
