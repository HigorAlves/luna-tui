// Which of a repository's checks a change calls for. Pure; the machine's verifying stage and the
// factory's `run_checks` tool both use it, so one rule picks the checks.
import picomatch from "picomatch";

import type { CheckSpec } from "../stage/stage.ts";

/** The checks a change calls for: one with `paths` only when a changed file matches one of
 *  them, one without always. An unknown change (null) keeps every check, never skipping by accident. */
export function selectChecks(checks: CheckSpec[], changedPaths: string[] | null): CheckSpec[] {
  if (changedPaths === null) return checks;
  return checks.filter((check) => {
    if (!check.paths || check.paths.length === 0) return true;
    const matches = picomatch(check.paths, { dot: true });
    return changedPaths.some((path) => matches(path));
  });
}

/** Why a check with `paths` was left out, for the report. */
export const skippedReason = (check: CheckSpec): string => `no change under ${(check.paths ?? []).join(", ")}`;
