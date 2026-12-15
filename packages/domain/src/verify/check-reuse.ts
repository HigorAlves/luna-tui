// Which of a card's checks Verify can keep from an earlier run instead of running again: a fix round touches a few files, and Discover's
// whole suite took an hour on each of DISCOVER-300's nine Verify attempts. Pure.
import type { CheckSpec } from "@hardness/contracts";
import picomatch from "picomatch";

import { isDocPath } from "@domain/shared/docs-only.ts";

/** A check that passed on the card: the commit it ran on, and the card's base then. */
export interface KeptCheck {
  commit: string;
  base: string | null;
}

/** The reason to keep `check`'s earlier pass, or null to run it. It is kept only when the card's base has not moved since (a new base changes
 *  the code under every check), and the files the card changed since that pass do not reach it: none matches its `paths`, or, for a check
 *  with no `paths` (the whole suite), they are documentation only. Unknown changes, a check that never passed, or an unknown base run it. */
export function reusedCheck(check: Partial<CheckSpec>, kept: KeptCheck | undefined, base: string | null, changed: readonly string[] | null): string | null {
  if (!kept || !base || kept.base !== base || changed === null) return null;
  const matches = check.paths && check.paths.length > 0 ? picomatch(check.paths, { dot: true }) : null;
  const reaches = matches ? changed.some((path) => matches(path)) : !changed.every((path) => isDocPath(path));
  return reaches ? null : `passed at ${kept.commit.slice(0, 8)}, the fix touched none of its paths`;
}
