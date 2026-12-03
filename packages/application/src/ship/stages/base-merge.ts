// The end of Build, before the card moves to Verify: a branch that conflicts with its base is found now, not after Verify passed and the PR
// is open. When the base's tip conflicts with the branch, the merge round runs here (the addressing pack resolves the files, the project's
// checks prove the result), so Verify's hour of checks proves the merged tree, and Deliver never opens a conflicting PR. No conflict: nothing
// changes. The merge stays on the card (no PR exists yet, nothing is pushed). It runs where it runs everywhere: on a fresh clone of the card's
// own repository, or the card's own folder, never by pointing host git at a directory a container wrote.
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import type { MergeInput, MergeOutcome } from "./ship-merge.ts";

export interface BaseMergeDeps {
  /** Fetches the base's tip and says whether merging it into the branch conflicts; null when it cannot be had or said (nothing is done then). */
  probe: (context: StageContext) => Promise<{ tip: string; name: string; conflicts: boolean } | null>;
  /** The merge round (`mergeRound`), wired by the bootstrap. */
  mergeRound: (context: StageContext, input: MergeInput) => Promise<MergeOutcome>;
}

/** Wraps Build's runner: when it passes, the base is probed and a conflict is merged before the card goes on. */
export function withBaseMerge(inner: StageRunner, deps: BaseMergeDeps): StageRunner {
  return async (context) => {
    const result = await inner(context);
    if (result.outcome !== "pass") return result;
    const { task } = context;
    if (!task.worktreePath || !task.branch) return result;
    const found = await deps.probe(context).catch(() => null);
    if (!found?.conflicts) return result;
    const merged = await deps.mergeRound(context, { slug: "", number: null, base: { sha: found.tip, name: found.name }, label: "build", pack: null });
    if (merged.ok) return { ...result, detail: { ...result.detail, baseMerged: { onto: found.name, base: found.tip, resolved: merged.resolved, head: merged.head } } };
    // The round could not land the merge: a person decides, with the machine's suggestion first. Verify is not asked to prove an unmerged tree.
    const reason = String(merged.result.detail?.reason ?? merged.result.detail?.error ?? "the merge did not land");
    return {
      ...merged.result,
      outcome: "escalated",
      detail: {
        ...merged.result.detail,
        step: "base_merge",
        reason: `Build is done, but the branch conflicts with ${found.name} and the merge did not land: ${reason}`,
        options: [`merge ${found.name} into the branch again and resolve the conflicts`, "merge the base branch into the branch by hand, then approve"],
        fault: "base",
        tried: [`probed ${found.name} (${found.tip.slice(0, 7)}) at the end of Build and found a conflict`, "ran the merge round on a fresh clone"],
      },
    };
  };
}
