// Moves a card's branch onto the latest default branch, so a person never sees in it changes the card did not make. One core for the start of
// every writable run (pack-runner) and for the sweep's rebase when a check fails on the base too (verify/stages/sweep-baseline.ts).

export interface LatestDefaultDeps {
  /** The default branch's tip, fetched, and whether merging it into the card conflicts; null when it cannot be read. */
  probe(): Promise<{ tip: string; conflicts: boolean } | null>;
  /** Whether the card's branch already holds `tip`. */
  holds(tip: string): Promise<boolean>;
  dirty(): Promise<boolean>;
  head(): Promise<string>;
  /** Replays the card's own commits onto the default branch; a stop is aborted and changes nothing. */
  rebase(): Promise<{ ok: boolean }>;
  /** The first commit after `base` on the card's branch: its tests commit, when it has one. */
  firstAfter(base: string): Promise<string | null>;
}

export type Moved = { from: string; to: string; base: string; testsCommit?: string };

/** `moved`: the card now starts at `base`. `stays`: the default branch moved, but the card was left where it is, with why. Null: nothing to do
 *  (the card already holds the tip, or the default branch cannot be read). A card with no commits of its own is a fast-forward. */
export async function onLatestDefault(input: { hasTestsCommit: boolean }, deps: LatestDefaultDeps): Promise<{ moved: Moved } | { stays: string } | null> {
  const probed = await deps.probe().catch(() => null);
  if (!probed || (await deps.holds(probed.tip).catch(() => true))) return null;
  if (await deps.dirty().catch(() => true)) return { stays: "it has uncommitted work" };
  if (probed.conflicts) return { stays: `its commits conflict with the default branch at ${probed.tip.slice(0, 8)}` };
  const from = await deps.head();
  if (!(await deps.rebase().catch(() => ({ ok: false }))).ok) return { stays: "the rebase onto the default branch did not apply cleanly" };
  const to = await deps.head();
  const testsCommit = input.hasTestsCommit ? await deps.firstAfter(probed.tip).catch(() => null) : null;
  return { moved: { from, to, base: probed.tip, ...(testsCommit ? { testsCommit } : {}) } };
}

/** The tests commit a card has now: the one a finished step recorded, followed through each rename the machine logged when it replayed the card
 *  (`testsFrom` → `testsCommit` on a move, `from` → `to` on a remap). A rename that loops stops after one pass of the list. */
export function followTestsCommit(commit: string, renames: ReadonlyArray<{ from: string; to: string }>): string {
  let current = commit;
  for (let i = 0; i < renames.length; i++) {
    const next = renames.find((r) => r.from === current)?.to;
    if (!next || next === current) break;
    current = next;
  }
  return current;
}
