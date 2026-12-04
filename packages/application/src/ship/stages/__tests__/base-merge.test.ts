import { describe, expect, it, vi } from "vitest";

import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { withBaseMerge } from "../base-merge.ts";

const context = { task: { id: "t1", worktreePath: "/wt", branch: "card" }, runId: "r1", attempt: 1, approvals: [], signal: new AbortController().signal } as unknown as StageContext;
const built: StageResult = { outcome: "pass", detail: { step: "implementing" } };
const TIP = "a".repeat(40);

function setup(over: { build?: StageResult; found?: { tip: string; name: string; conflicts: boolean } | null; merge?: Awaited<ReturnType<Parameters<typeof withBaseMerge>[1]["mergeRound"]>> } = {}) {
  const inner = vi.fn(async () => over.build ?? built);
  const probe = vi.fn(async () => ("found" in over ? over.found! : { tip: TIP, name: "main", conflicts: true }));
  const mergeRound = vi.fn(async () => over.merge ?? { ok: true as const, head: "b".repeat(40), resolved: ["doc.md"], result: { outcome: "escalated" } as StageResult });
  return { run: withBaseMerge(inner, { probe, mergeRound }), inner, probe, mergeRound };
}

describe("the base is merged at the end of Build, before Verify", () => {
  it("runs the merge round when the base's tip conflicts, on the card with no PR, and hands Verify the merged tree", async () => {
    const { run, mergeRound } = setup();
    const result = await run(context);
    expect(mergeRound).toHaveBeenCalledWith(context, { slug: "", number: null, base: { sha: TIP, name: "main" }, label: "build", pack: null });
    expect(result).toMatchObject({ outcome: "pass", detail: { step: "implementing", baseMerged: { onto: "main", base: TIP, resolved: ["doc.md"] } } });
  });

  it("changes nothing when there is no conflict, and when the probe cannot say", async () => {
    for (const found of [{ tip: TIP, name: "main", conflicts: false }, null]) {
      const { run, mergeRound } = setup({ found });
      expect(await run(context)).toBe(built);
      expect(mergeRound).not.toHaveBeenCalled();
    }
  });

  it("probes nothing when Build did not pass", async () => {
    const failed: StageResult = { outcome: "fail", detail: { error: "red" } };
    const { run, probe, mergeRound } = setup({ build: failed });
    expect(await run(context)).toBe(failed);
    expect(probe).not.toHaveBeenCalled();
    expect(mergeRound).not.toHaveBeenCalled();
  });

  it("asks a person when the round cannot land the merge, with the suggestion first and the reason Verify never runs on an unmerged tree", async () => {
    const { run } = setup({ merge: { ok: false, result: { outcome: "escalated", detail: { reason: "the checks failed after merging main", escalation: "other" } } } });
    const result = await run(context);
    expect(result.outcome).toBe("escalated");
    expect(result.detail).toMatchObject({ fault: "base", reason: expect.stringContaining("the checks failed after merging main") });
    expect((result.detail?.options as string[])[0]).toMatch(/merge main into the branch again/);
    expect(result.detail?.tried).toHaveLength(2);
  });
});
