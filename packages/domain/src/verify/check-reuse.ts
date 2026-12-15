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

/** A file whose change means the dependencies changed: every check runs again. Matched on the file's name, at any depth. */
const LOCKFILE = /(^|\/)(package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb?|uv\.lock|poetry\.lock|Pipfile\.lock|requirements[^/]*\.txt|go\.sum|Cargo\.lock|Gemfile\.lock|composer\.lock)$/;

/** The reason to keep `check`'s earlier pass, or null to run it. The files the card changed since that pass (`changed`) must not reach it:
 *  none matches its `paths`, or, for a check with no `paths` (the whole suite), they are documentation only. When the card moved onto a newer
 *  default branch since, the files that branch changed between the two bases (`baseChanged`) must not reach it either, and none of them may
 *  be a lockfile (the dependencies changed): a base that moves on every run must not run the whole suite on every run. Unknown changes, a
 *  check that never passed, or an unknown base run it. */
export function reusedCheck(check: Partial<CheckSpec>, kept: KeptCheck | undefined, base: string | null, changed: readonly string[] | null, baseChanged?: readonly string[] | null): string | null {
  if (!kept || !base || changed === null) return null;
  const moved = kept.base !== base;
  if (moved && (!kept.base || !baseChanged || baseChanged.some((path) => LOCKFILE.test(path)))) return null;
  const all = moved ? [...changed, ...baseChanged!] : changed;
  const matches = check.paths && check.paths.length > 0 ? picomatch(check.paths, { dot: true }) : null;
  const reaches = matches ? all.some((path) => matches(path)) : !all.every((path) => isDocPath(path));
  if (reaches) return null;
  return moved ? `passed at ${kept.commit.slice(0, 8)}; neither the fix nor the base's new commits touched its paths` : `passed at ${kept.commit.slice(0, 8)}, the fix touched none of its paths`;
}
