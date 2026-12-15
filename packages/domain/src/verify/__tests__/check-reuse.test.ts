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

  describe("after a move onto a newer default branch", () => {
    const NEW = "d".repeat(40);
    const admin = { name: "admin unit", run: "yarn test", paths: ["apps/admin/**"] };
    const moved = `passed at ${KEPT.commit.slice(0, 8)}; neither the fix nor the base's new commits touched its paths`;

    it("keeps a check that neither the fix nor the base's new commits reach, and reruns the ones either side touched", () => {
      const fix = ["apps/client/src/viewer.ts"];
      const base = ["apps/admin/src/main.tsx"];
      expect(reusedCheck(api, KEPT, NEW, fix, base)).toBe(moved);
      expect(reusedCheck(client, KEPT, NEW, fix, base)).toBeNull();
      expect(reusedCheck(admin, KEPT, NEW, fix, base)).toBeNull();
    });

    it("reruns every check when the base changed a lockfile: the dependencies changed", () => {
      expect(reusedCheck(api, KEPT, NEW, ["apps/client/src/viewer.ts"], ["yarn.lock"])).toBeNull();
      expect(reusedCheck(api, KEPT, NEW, [], ["services/billing/requirements-dev.txt"])).toBeNull();
      expect(reusedCheck(api, KEPT, NEW, [], ["go.sum"])).toBeNull();
    });

    it("reruns a check with no paths after a code change on the base, and keeps it after a docs-only base change", () => {
      expect(reusedCheck(suite, KEPT, NEW, [], ["apps/admin/src/main.tsx"])).toBeNull();
      expect(reusedCheck(suite, KEPT, NEW, ["docs/notes.md"], ["README.md", "docs/api.md"])).toBe(moved);
    });

    it("reruns when the base's changes are unknown", () => {
      expect(reusedCheck(api, KEPT, NEW, ["apps/client/src/viewer.ts"], null)).toBeNull();
      expect(reusedCheck(api, KEPT, NEW, ["apps/client/src/viewer.ts"])).toBeNull();
    });
  });

  it("runs a check that never passed, and one whose changed files are unknown", () => {
    expect(reusedCheck(api, undefined, BASE, ["apps/client/src/viewer.ts"])).toBeNull();
    expect(reusedCheck(api, KEPT, BASE, null)).toBeNull();
  });
});
