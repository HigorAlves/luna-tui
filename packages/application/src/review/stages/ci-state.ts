// Whether a review waits for the PR's own checks. A review of a PR whose checks are red or still running is spent on code that will change, so it
// starts when they are green: until then the card watches the PR (`reason: "ci_wait"`), and the PR watch sends it back. A PR with no checks is
// reviewed at once, and so is a waiting card that a person sends back.
import { type CheckRunNode, type StatusContextNode, summarizeChecks } from "@hardness/domain/github";

/** What the review's detail keeps of the checks it waits for. */
export interface CiHold {
  state: "pending" | "failure";
  /** The commit the checks ran on. */
  head: string | null;
  passed: number;
  total: number;
  /** The names of the failed checks, at most `FAILING_SHOWN`. */
  failing: string[];
}

const FAILING_SHOWN = 10;

/** The hold of a PR whose checks are red or running; null when they are green or the PR has none. */
export function ciHoldOf(rollup: ReadonlyArray<CheckRunNode | StatusContextNode>, head: string | null): CiHold | null {
  const checks = summarizeChecks([...rollup]);
  if (checks.state !== "pending" && checks.state !== "failure") return null;
  return { state: checks.state, head, passed: checks.passed, total: checks.total, failing: checks.failed.slice(0, FAILING_SHOWN).map((c) => c.name) };
}

/** The hold, as the card says it. */
export function ciHoldText(hold: CiHold, failed: number): string {
  const tail = "The review starts when they are green. Send the card back to review it now.";
  if (hold.state === "failure") return `Not reviewed: ${failed} of ${hold.total} checks of this pull request failed (${hold.failing.join(", ")}). ${tail}`;
  return `Not reviewed yet: ${hold.total - hold.passed} of ${hold.total} checks of this pull request are still running. ${tail}`;
}
