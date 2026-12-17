import type { Finding } from "@hardness/contracts";

/** A review finding below this confidence is not reported as a finding: the prompt says so, and this is where the code holds it. */
export const FINDING_CONFIDENCE_BAR = 0.8;

/** A finding under the bar becomes a note for the report (`review_note`): it stays visible to a person and never goes to Build as work. */
export function holdBackUnsure<T extends Finding>(findings: readonly T[]): T[] {
  return findings.map((f) => (f.confidence < FINDING_CONFIDENCE_BAR && f.review_note !== true ? { ...f, review_note: true } : f));
}
