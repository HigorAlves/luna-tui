// What Build's parallel writers (RFC 0014) leave in the card's ledger, and the plan as one of them reads it. Everything here comes from the machine's own
// `build.writer` rows and from the commits it took; a writer's ledger only says which of its steps a commit belongs to. Pure.
import type { Ledger, LedgerSlice, Slice } from "@hardness/contracts";

/** A step whose commit the machine put on the card's branch. */
export interface LandedStep {
  /** The step's number in the plan, from 1. */
  id: number;
  title: string;
  /** The commit on the card's branch (the machine's pick, not the writer's own). */
  commit: string;
  actualLoc: number | null;
}

const SHA = /^[0-9a-f]{40,64}$/;

const stepOf = (value: unknown): LandedStep[] => {
  const row = value as Partial<LandedStep> | null;
  if (!row || typeof row !== "object" || !Number.isInteger(row.id) || (row.id as number) < 1 || typeof row.title !== "string" || typeof row.commit !== "string" || !SHA.test(row.commit)) return [];
  return [{ id: row.id as number, title: row.title, commit: row.commit, actualLoc: Number.isInteger(row.actualLoc) ? (row.actualLoc as number) : null }];
};

/** The steps of one `build.writer` payload that landed; none for any other state. */
export const landedSteps = (payload: Record<string, unknown>): LandedStep[] => (payload.state === "landed" && Array.isArray(payload.rows) ? payload.rows.flatMap(stepOf) : []);

/** The files outside the plan a landed writer declared, with the scope check passed in its run; none for any other state. */
export const landedOutOfMap = (payload: Record<string, unknown>): string[] => (payload.state === "landed" && Array.isArray(payload.outOfMap) ? payload.outOfMap.filter((p): p is string => typeof p === "string" && p !== "") : []);

/** The card's ledger with what landed since it was written: each landed step committed, by title. Whether its commit is still on the branch is the reader's to check (`resumeLedger`). */
export function foldLanded(ledger: Ledger | null, payloads: readonly Record<string, unknown>[]): Ledger | null {
  const steps = payloads.flatMap(landedSteps);
  if (steps.length === 0) return ledger;
  const slices: LedgerSlice[] = (ledger?.slices ?? []).map((s) => ({ ...s }));
  for (const step of steps) {
    const at = slices.findIndex((s) => s.title === step.title);
    const row: LedgerSlice = { ...(at >= 0 ? slices[at]! : { id: step.id, title: step.title, estLoc: null, note: null }), status: "committed", commit: step.commit, actualLoc: step.actualLoc };
    if (at >= 0) slices[at] = row;
    else slices.push(row);
  }
  return { schema: 1, slices };
}

/** Which steps of `planned` (the writer's own: number to the plan's title) the writer's ledger says are committed, each with the commit the machine made of it:
 *  `taken` are the writer's own commits, `picked` the machine's, in the same order. A step whose commit the machine did not take is not named. */
export function landedCommits(ledger: Ledger | null, planned: ReadonlyMap<number, string>, taken: readonly string[], picked: readonly string[]): LandedStep[] {
  return (ledger?.slices ?? []).flatMap((s) => {
    const title = planned.get(s.id);
    if (title === undefined || s.status !== "committed" || !s.commit || s.commit.length < 7) return [];
    const at = taken.findIndex((sha) => sha.startsWith(s.commit!));
    const commit = at >= 0 ? picked[at] : undefined;
    return commit ? [{ id: s.id, title, commit, actualLoc: s.actualLoc ?? null }] : [];
  });
}

const NOT_YOURS = "not yours: it is done, or another writer builds it";

/** The plan's slices as one writer reads them: its own in full, the others one line each, all at their own numbers. */
export const writerSlices = (slices: readonly Slice[], steps: readonly number[]): Slice[] => slices.map((s, i) => (steps.includes(i + 1) ? s : { ...s, touchpoints: [], acceptance: [NOT_YOURS] }));
