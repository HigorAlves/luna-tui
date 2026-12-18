// The golden cases run in `golden-cases.<group>.test.ts` (see `golden-suite.ts`). This file guards the split.
import { existsSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { packsWithGolden } from "./check-case.ts";
import { EVALS, GOLDEN_GROUPS, STAGE_PACKS } from "./golden-suite.ts";

describe("the stage packs' golden cases", () => {
  const packs = packsWithGolden(EVALS);

  it("are under the packs that read a repository only", () => {
    expect(packs.length).toBeGreaterThan(0);
    for (const pack of packs) expect(STAGE_PACKS, pack).toContain(pack);
  });

  it("are all in exactly one test file group", () => {
    const grouped = Object.values(GOLDEN_GROUPS).flat();
    expect(new Set(grouped).size, "a pack is in two groups").toBe(grouped.length);
    for (const pack of packs) expect(grouped, `${pack} has golden cases but is in no group`).toContain(pack);
    for (const group of Object.keys(GOLDEN_GROUPS)) expect(existsSync(join(import.meta.dirname, `golden-cases.${group}.test.ts`)), `group ${group} has no test file`).toBe(true);
  });
});
