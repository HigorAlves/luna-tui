import type { Ledger } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { resumeLedger } from "../ledger-resume.ts";

const plan = (...titles: string[]) => titles.map((title, i) => ({ title, est_loc: 10 * (i + 1) }));
const row = (id: number, title: string, status: Ledger["slices"][number]["status"], commit: string | null = null): Ledger["slices"][number] => ({ id, title, status, commit });
const ledger = (...slices: Ledger["slices"]): Ledger => ({ schema: 1, slices });
const everything = () => true;
const resume = (input: Parameters<typeof resumeLedger>[0]) => resumeLedger(input)!;

describe("resumeLedger: the ledger a resumed Build run starts from", () => {
  it("seeds every slice of the plan as pending when the card has no ledger left to resume from (an empty ledger cost a run its first calls)", () => {
    const out = resume({ planned: plan("Add export", "Wire the button"), previous: null, reachable: everything });
    expect(out).toEqual({ schema: 1, slices: [expect.objectContaining({ id: 1, title: "Add export", status: "pending", commit: null, estLoc: 10 }), expect.objectContaining({ id: 2, title: "Wire the button", status: "pending", commit: null, estLoc: 20 })] });
  });

  it("keeps a committed slice and its commit when the plan still has it", () => {
    const out = resume({ planned: plan("Add export", "Wire the button"), previous: ledger(row(1, "Add export", "committed", "abc1234"), row(2, "Wire the button", "pending")), reachable: everything });
    expect(out.slices.map((s) => [s.id, s.status, s.commit])).toEqual([[1, "committed", "abc1234"], [2, "pending", null]]);
  });

  it("renumbers a committed slice that moved in a re-plan, matching it by title, and leaves the new slices pending (the plan went from 13 slices to 25)", () => {
    const previous = ledger(row(1, "Add export", "committed", "aaa1111"), row(2, "Wire the button", "committed", "bbb2222"));
    const out = resume({ planned: plan("Schema for export", "Wire the button", "Add export", "Docs"), previous, reachable: everything });
    expect(out.slices.map((s) => [s.id, s.title, s.status, s.commit])).toEqual([[1, "Schema for export", "pending", null], [2, "Wire the button", "committed", "bbb2222"], [3, "Add export", "committed", "aaa1111"], [4, "Docs", "pending", null]]);
  });

  it("matches titles without regard to case and spacing", () => {
    const out = resume({ planned: plan("Add  Export"), previous: ledger(row(7, " add export ", "committed", "abc1234")), reachable: everything });
    expect(out.slices[0]).toMatchObject({ id: 1, status: "committed", commit: "abc1234" });
  });

  it("does not trust a committed slice whose commit is no longer on the branch: it is pending again", () => {
    const out = resume({ planned: plan("Add export"), previous: ledger(row(1, "Add export", "committed", "gone000")), reachable: (sha) => sha !== "gone000" });
    expect(out.slices[0]).toMatchObject({ status: "pending", commit: null });
  });

  it("carries a slice that was red or green, which has no commit to check", () => {
    const out = resume({ planned: plan("A", "B"), previous: ledger(row(1, "A", "green"), row(2, "B", "red")), reachable: everything });
    expect(out.slices.map((s) => s.status)).toEqual(["green", "red"]);
  });

  it("uses a previous slice for one new slice only", () => {
    const out = resume({ planned: plan("A", "A"), previous: ledger(row(1, "A", "committed", "abc1234")), reachable: everything });
    expect(out.slices.map((s) => s.status)).toEqual(["committed", "pending"]);
  });

  it("keeps the ui-designer's ownership of a slice it matched", () => {
    const out = resume({ planned: plan("Hero"), previous: ledger({ ...row(4, "Hero", "committed", "abc1234"), owner: "ui-designer" }), reachable: everything });
    expect(out.slices[0]).toMatchObject({ owner: "ui-designer" });
  });

  it("returns the previous ledger as it was when the run has no plan (a PR task seeds its own)", () => {
    const previous = ledger(row(1, "Fix CI", "committed", "abc1234"));
    expect(resumeLedger({ planned: [], previous, reachable: everything })).toEqual(previous);
    expect(resumeLedger({ planned: [], previous: null, reachable: everything })).toBeNull();
  });
});
