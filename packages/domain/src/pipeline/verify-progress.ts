// Whether a failed Verify round made progress on what the round before it found. Pure.
//
// An item is one thing Verify says is wrong, as a stable key: a finding, a failing check with one of its failing lines, an unmet case.
// A round makes progress when the fix round before it removed at least one item, or when nothing of the round before is still there.
// Only rounds with no progress count toward asking a person, so a card that keeps getting better keeps going.

export interface VerifyRound {
  progress: boolean;
  /** Items of the round before that are gone now. */
  fixed: string[];
  /** Items of the round before that failed again. */
  still: string[];
  /** Items this round found that the round before did not. */
  new: string[];
}

export function verifyProgress(prev: readonly string[] | undefined, now: readonly string[]): VerifyRound {
  const current = [...new Set(now)].sort();
  if (prev === undefined) return { progress: true, fixed: [], still: [], new: current };
  const before = new Set(prev);
  const after = new Set(current);
  const fixed = [...before].filter((item) => !after.has(item)).sort();
  const still = current.filter((item) => before.has(item));
  const added = current.filter((item) => !before.has(item));
  return { progress: fixed.length > 0 || still.length === 0, fixed, still, new: added };
}
