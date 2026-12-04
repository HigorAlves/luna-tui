import type { Ledger } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { resumeLedger } from "../ledger-resume.ts";
import { foldLanded, landedCommits, writerSlices } from "../writer-ledger.ts";

const A = "a".repeat(40);
const B = "b".repeat(40);
const ledger = (...slices: Ledger["slices"]): Ledger => ({ schema: 1, slices });
const landed = (rows: unknown) => ({ state: "landed", rows });

describe("foldLanded: what the machine landed, over the card's last ledger", () => {
  it("marks a landed step committed with its commit on the branch, by title, whatever the ledger said", () => {
    const out = foldLanded(ledger({ id: 1, title: "One", status: "committed", commit: A }, { id: 2, title: "Two", status: "red", commit: null }), [landed([{ id: 2, title: "Two", commit: B, actualLoc: 12 }])]);
    expect(out?.slices.map((s) => [s.id, s.status, s.commit])).toEqual([[1, "committed", A], [2, "committed", B]]);
  });

  it("starts a ledger from the landed steps alone, which a resumed run maps onto the plan", () => {
    const out = foldLanded(null, [landed([{ id: 2, title: "Two", commit: B, actualLoc: null }])]);
    const resumed = resumeLedger({ planned: [{ title: "One", est_loc: 5 }, { title: "Two", est_loc: 5 }], previous: out, reachable: () => true });
    expect(resumed?.slices.map((s) => [s.id, s.status, s.commit])).toEqual([[1, "pending", null], [2, "committed", B]]);
  });

  it("reads only landed rows of the shape the machine writes", () => {
    expect(foldLanded(null, [{ state: "dropped", rows: [{ id: 1, title: "One", commit: A }] }, landed("no"), landed([{ id: 1, title: "One", commit: "not a sha" }, { id: 0, title: "x", commit: A }])])).toBeNull();
    const given = ledger({ id: 1, title: "One", status: "pending", commit: null });
    expect(foldLanded(given, [])).toBe(given);
  });
});

describe("landedCommits: which of a writer's steps its commits on the branch are", () => {
  const planned = new Map([[2, "Two"], [3, "Three"], [4, "Four"]]);
  const rows = [{ id: 2, title: "a title the agent changed", status: "committed", commit: A.slice(0, 7), actualLoc: 9 }, { id: 3, title: "Three", status: "committed", commit: "c".repeat(40) }, { id: 4, title: "Four", status: "green", commit: A }, { id: 5, title: "Five", status: "committed", commit: A }] as Ledger["slices"];
  it("names a step, by the plan's title, only when its row is committed, it is the writer's and its commit is one the machine took", () => {
    expect(landedCommits(ledger(...rows), planned, [A], [B])).toEqual([{ id: 2, title: "Two", commit: B, actualLoc: 9 }]);
  });
  it("names nothing without a ledger or for a commit too short to be one", () => {
    expect(landedCommits(null, planned, [A], [B])).toEqual([]);
    expect(landedCommits(ledger({ id: 2, title: "Two", status: "committed", commit: "aaa" }), planned, [A], [B])).toEqual([]);
  });
});

describe("writerSlices: the plan as one writer reads it", () => {
  const slice = (title: string) => ({ title, est_loc: 10, touchpoints: [`src/${title}.ts`], acceptance: ["works"] });
  it("keeps the writer's steps in full at their own numbers and every other as one line with no files", () => {
    const out = writerSlices([slice("one"), slice("two"), slice("three")], [2]);
    expect(out[1]).toEqual(slice("two"));
    for (const other of [out[0]!, out[2]!]) {
      expect(other.touchpoints).toEqual([]);
      expect(other.acceptance).toHaveLength(1);
      expect(other.acceptance[0]).toContain("not yours");
    }
    expect(out.map((s) => s.title)).toEqual(["one", "two", "three"]);
  });
});
