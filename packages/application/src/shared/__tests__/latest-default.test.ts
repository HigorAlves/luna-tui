import { describe, expect, it } from "vitest";

import { followTestsCommit, onLatestDefault, type LatestDefaultDeps } from "../latest-default.ts";

const OLD = "a".repeat(40);
const TIP = "b".repeat(40);
const MOVED = "c".repeat(40);

/** A card on OLD, the default branch at TIP; what the rebase did is recorded. */
const card = (over: Partial<LatestDefaultDeps> = {}) => {
  let head = OLD;
  const rebased: string[] = [];
  const deps: LatestDefaultDeps = {
    probe: async () => ({ tip: TIP, conflicts: false }),
    holds: async () => false,
    dirty: async () => false,
    head: async () => head,
    rebase: async () => (rebased.push(head), (head = MOVED), { ok: true }),
    firstAfter: async () => "d".repeat(40),
    ...over,
  };
  return { deps, rebased };
};

describe("onLatestDefault", () => {
  it("moves a card the default branch has passed onto its tip, and says where it now starts", async () => {
    const { deps, rebased } = card();
    expect(await onLatestDefault({ hasTestsCommit: false }, deps)).toEqual({ moved: { from: OLD, to: MOVED, base: TIP } });
    expect(rebased).toEqual([OLD]);
  });

  it("replays a card's own commits and keeps its tests commit as the first commit after the new base", async () => {
    const { deps } = card();
    expect(await onLatestDefault({ hasTestsCommit: true }, deps)).toEqual({ moved: { from: OLD, to: MOVED, base: TIP, testsCommit: "d".repeat(40) } });
  });

  it("does nothing for a card already on the tip, or when the default branch cannot be read", async () => {
    for (const over of [{ holds: async () => true }, { probe: async () => null }]) {
      const { deps, rebased } = card(over);
      expect(await onLatestDefault({ hasTestsCommit: false }, deps)).toBeNull();
      expect(rebased).toEqual([]);
    }
  });

  it("leaves a card with uncommitted work, a conflict or a failed rebase where it is, and says why", async () => {
    const cases: Array<[Partial<LatestDefaultDeps>, RegExp]> = [
      [{ dirty: async () => true }, /uncommitted work/],
      [{ probe: async () => ({ tip: TIP, conflicts: true }) }, /conflict/],
      [{ rebase: async () => ({ ok: false }) }, /rebase/],
    ];
    for (const [over, why] of cases) {
      const { deps } = card(over);
      const out = await onLatestDefault({ hasTestsCommit: false }, deps);
      expect(out).toEqual({ stays: expect.stringMatching(why) });
    }
  });
});

describe("followTestsCommit", () => {
  it("follows the recorded tests commit through every rename a move or a remap logged, in order", () => {
    const renames = [{ from: "t1", to: "t2" }, { from: "x", to: "y" }, { from: "t2", to: "t3" }];
    expect(followTestsCommit("t1", renames)).toBe("t3");
    expect(followTestsCommit("t2", renames)).toBe("t3");
  });

  it("keeps a commit no rename names, and stops on a loop", () => {
    expect(followTestsCommit("t9", [{ from: "t1", to: "t2" }])).toBe("t9");
    expect(followTestsCommit("a", [{ from: "a", to: "b" }, { from: "b", to: "a" }])).toMatch(/^[ab]$/);
  });
});
