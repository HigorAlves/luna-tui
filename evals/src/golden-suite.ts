// Every agent-pack case with golden legs, self-tested without docker or a model: each loads, its right answer is on the pack's schema and
// passes its answer checks, and `check-case` (git only; `run` checks skipped) finds it well behaved. `pnpm eval check-case` runs the rest.
// The packs are split over `golden-cases.<group>.test.ts` files so that vitest runs them in separate workers.
import { mkdtempSync, readFileSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { beforeAll, describe, expect, it } from "vitest";

import { PACKS, type PackId } from "@hardness/contracts";

import { loadCases } from "./cases.ts";
import { checkCase, formatCaseReport, packsWithGolden } from "./check-case.ts";
import { isRepoCheck, runCheck } from "./expect.ts";
import { withDummies } from "./repo-spec.ts";
import { useMachineRepos } from "./workspace.ts";

export const EVALS = resolve(import.meta.dirname, "..");
const ROOT = resolve(EVALS, "..");

/** The golden cases of these packs. Each test file gets its own worker, so its own machine-repos folder. */
export function goldenSuite(group: PackId[]): void {
  beforeAll(() => useMachineRepos(realpathSync(mkdtempSync(join(tmpdir(), "evals-golden-repos-")))));

  describe(`the golden cases of ${group.join(", ")}`, () => {
    const cases = packsWithGolden(EVALS)
      .filter((pack) => group.includes(pack))
      .flatMap((pack) => loadCases(EVALS, pack).map((c) => [`${pack}/${c.id}`, c] as const));

    it.each(cases)("%s: golden/right/answer.json is on the pack's schema and passes the answer checks", (_name, c) => {
      const answer = withDummies(JSON.parse(readFileSync(join(c.caseDir!, "golden", "right", "answer.json"), "utf8"))) as Record<string, unknown>;
      expect(PACKS[c.pack].answer.safeParse(answer).success).toBe(true);
      for (const check of c.expect.checks.filter((k) => !isRepoCheck(k))) expect(runCheck(answer, check), runCheck(answer, check).check).toMatchObject({ pass: true });
    });

    it.each(cases)("%s: check-case without docker (git only) finds it well behaved", async (_name, c) => {
      const report = await checkCase(c, ["right", "base", "wrong"], { root: ROOT, run: null });
      expect(report.ok, formatCaseReport(report)).toBe(true);
    }, 60_000);
  });
}

/** The agent packs the stage evals cover: the stages, the three review passes that have cases of their own, and the packs of a stage that read the repository (the code map, the fast test design, the CI watch, the retro). */
export const STAGE_PACKS: PackId[] = ["implementing", "build_tests", "verifying", "addressing", "reviewing", "test_design", "e2e", "setup", "review_supply", "review_privacy", "review_patterns", "code_map", "test_design_fast", "ci_watch", "reviewing_memory"];

/** The split of `STAGE_PACKS` over the test files, balanced by run time. A new pack goes in one group and in that group's file. */
export const GOLDEN_GROUPS: Record<string, PackId[]> = {
  a: ["reviewing_memory", "setup", "test_design"],
  b: ["verifying", "code_map", "e2e"],
  c: ["implementing", "test_design_fast", "review_patterns"],
  d: ["ci_watch", "build_tests", "review_privacy"],
  e: ["addressing", "reviewing", "review_supply"],
};
