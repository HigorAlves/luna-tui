// What the test writer is told when red_check rejects a test. The judge's bare words ("it asserts its own setup") sent DISC-53's writer back
// with nothing to change: it rewrote none of the flagged tests. A line names the scenario's outcome to assert, or the fixture to write. Pure.

export const RIGHT_REASON_PROBLEM = "the test fails for a reason other than the missing behaviour (a typo, an import, a path or a fixture)";
export const NOT_TAUTOLOGICAL_PROBLEM = "the test would still pass without the behaviour: it asserts its own setup (a scenario that already holds before the change goes in holdsToday, with its reason, and gets no test)";

const MISSING_FIXTURE = /\bfixtures?\b[^\n]*\b(?:exist|missing|not found|ENOENT)|ENOENT[^\n]*__fixtures__/i;

/** One review line for a rejected scenario: `<id>: <what to change>`. */
export function redReviewLine(scenario: { id: string; title: string; then?: string | null }, problem: string, output?: string): string {
  const outcome = (scenario.then ?? "").trim() || scenario.title;
  if (problem === NOT_TAUTOLOGICAL_PROBLEM) {
    return `${scenario.id}: the test would still pass without the behaviour. Rewrite it to assert this outcome itself: "${outcome}". A status code, a type or a shape check is not that outcome; compare the actual values (which rows, which keys, what changed). Only a scenario that already holds before the change goes in holdsToday.`;
  }
  if (problem === RIGHT_REASON_PROBLEM && output && MISSING_FIXTURE.test(output)) {
    return `${scenario.id}: the test fails because a fixture it reads is missing, not because the behaviour is. A fixture is the test's input: write it in this step, beside the test.`;
  }
  if (problem === RIGHT_REASON_PROBLEM) return `${scenario.id}: the test fails for a reason other than the missing behaviour. Fix the typo, import, path or fixture that makes it fail.`;
  return `${scenario.id}: ${problem}`;
}

/** What the implementer is told when its slice's red is judged to pass without the behaviour. holdsToday is the tests step's field, so it is not named. */
export const SLICE_NOT_TAUTOLOGICAL = "The test passes without the behaviour: it checks its own setup. Make it check the result that the slice must produce.";

/** The machine's own words for the test writer: what to change, with no quoted text. The scenario's outcome goes beside it, from `redReviewOutcome`. */
export function redReviewFix(scenario: { id: string; title: string; then?: string | null }, problem: string, output?: string): string {
  if (problem === NOT_TAUTOLOGICAL_PROBLEM) {
    return `${scenario.id}: the test passes without the behaviour. Assert the outcome given for ${scenario.id} below. A status code, a type or a shape check is not that outcome. Compare the actual values (which rows, which keys, what changed). Only a scenario that already holds before the change goes in holdsToday.`;
  }
  return redReviewLine(scenario, problem, output);
}

/** The scenario's outcome, quoted: model text, so it goes in a data block and never in an instruction. Null when the line needs none. */
export function redReviewOutcome(scenario: { id: string; title: string; then?: string | null }, problem: string): string | null {
  return problem === NOT_TAUTOLOGICAL_PROBLEM ? `${scenario.id}: "${(scenario.then ?? "").trim() || scenario.title}"` : null;
}
