import { describe, expect, it } from "vitest";

import { reusedCheck } from "../check-reuse.ts";

const BASE = "b".repeat(40);
const KEPT = { commit: "c".repeat(40), base: BASE };
const api = { name: "api unit", run: "yarn test", paths: ["apps/api/**"] };
const client = { name: "client unit", run: "yarn test", paths: ["apps/client/**"] };
const suite = { name: "lint", run: "yarn lint" };

describe("reusedCheck", () => {
  it("keeps a passing check whose paths the fix touched none of, and reruns one whose paths it touched (DISCOVER-300)", () => {
    const changed = ["apps/client/src/viewer.ts"];
    expect(reusedCheck(api, KEPT, BASE, changed)).toBe(`passed at ${KEPT.commit.slice(0, 8)}, the fix touched none of its paths`);
    expect(reusedCheck(client, KEPT, BASE, changed)).toBeNull();
  });

  it("reruns a check with no paths after a code change, and keeps it after a docs-only change", () => {
    expect(reusedCheck(suite, KEPT, BASE, ["apps/client/src/viewer.ts"])).toBeNull();
    expect(reusedCheck(suite, KEPT, BASE, ["docs/api.md", "README.md"])).toBe(`passed at ${KEPT.commit.slice(0, 8)}, the fix touched none of its paths`);
  });

  it("reruns every check once the card's base moved: the base changed under all of them", () => {
    expect(reusedCheck(api, KEPT, "d".repeat(40), ["apps/client/src/viewer.ts"])).toBeNull();
    expect(reusedCheck(suite, KEPT, null, ["docs/api.md"])).toBeNull();
  });

  it("runs a check that never passed, and one whose changed files are unknown", () => {
    expect(reusedCheck(api, undefined, BASE, ["apps/client/src/viewer.ts"])).toBeNull();
    expect(reusedCheck(api, KEPT, BASE, null)).toBeNull();
  });
});
