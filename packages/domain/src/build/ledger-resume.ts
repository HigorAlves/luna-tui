// The slice ledger a resumed Build run starts from, rebuilt by the machine from the approved plan and the card's earlier ledger, so the agent never
// seeds it by hand (a run that found it empty or numbered for an older plan spent its first calls on slice_set from `git log`). Pure.
import type { Ledger, LedgerSlice } from "@hardness/contracts";

const same = (title: string): string => title.replace(/\s+/g, " ").trim().toLowerCase();

/** One row per slice of the plan, ids counting up from 1 in the plan's order. A row of the earlier ledger with the same title carries its status over, its
 *  commit too when `reachable` says it is still on the branch (a committed slice whose commit is gone is pending again); each earlier row is used once.
 *  No plan slices (a PR task has no plan): the earlier ledger as it was. */
export function resumeLedger(input: { planned: readonly { title: string; est_loc?: number | null }[]; previous: Ledger | null; reachable: (sha: string) => boolean }): Ledger | null {
  if (input.planned.length === 0) return input.previous;
  const unused = new Map<number, LedgerSlice>((input.previous?.slices ?? []).map((s, at) => [at, s]));
  const slices: LedgerSlice[] = input.planned.map((slice, at) => {
    const found = [...unused].find(([, old]) => same(old.title) === same(slice.title));
    const base = { id: at + 1, title: slice.title, estLoc: slice.est_loc ?? null, actualLoc: null, note: null };
    if (!found) return { ...base, status: "pending", commit: null };
    unused.delete(found[0]);
    const old = found[1];
    const owner = old.owner ? { owner: old.owner } : {};
    if (old.status === "committed") return old.commit && input.reachable(old.commit) ? { ...base, ...owner, status: "committed", commit: old.commit, actualLoc: old.actualLoc ?? null } : { ...base, ...owner, status: "pending", commit: null };
    if (old.status === "red" || old.status === "green" || old.status === "escalated") return { ...base, ...owner, status: old.status, commit: null, note: old.note ?? null };
    return { ...base, ...owner, status: "pending", commit: null };
  });
  return { schema: 1, slices };
}
