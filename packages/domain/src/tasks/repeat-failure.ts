import type { StageRunRow } from "./task.ts";

/** An error text with its numbers and hashes taken out: two runs of one failure differ only in those. */
export function normaliseError(text: string): string {
  return text
    .replace(/\b(?=[0-9a-f]*\d)[0-9a-f]{7,64}\b/gi, "#")
    .replace(/\d+(?:\.\d+)?/g, "#")
    .replace(/\s+/g, " ")
    .trim();
}

type RunFacts = Pick<StageRunRow, "stage" | "status" | "outcome" | "error" | "inputCommit" | "outputCommit" | "startedAt">;

const same = (a: string, b: string): boolean => a.startsWith(b) || b.startsWith(a);

/**
 * The reason to ask a person at once, or null. The latest run of the stage failed as the run before it did, and the branch is where that run started:
 * the run changed nothing, so another run starts from the same commit with the same findings and ends the same way. `since` (epoch ms) is the last
 * answer of a person: a run from before it does not count, since the answer may have changed the plan, a locked test or the branch.
 * A run that starts in the answer's own millisecond counts: the answer started it.
 */
export function certainRepeat(input: { runs: RunFacts[]; head: string | null; since: number; stage?: string }): string | null {
  const [now, before] = input.runs
    .filter((r) => (input.stage === undefined || r.stage === input.stage) && r.startedAt.getTime() >= input.since)
    .sort((a, b) => b.startedAt.getTime() - a.startedAt.getTime());
  if (!now || !before) return null;
  if (now.status !== "failed" || before.status !== "failed" || now.outcome !== "fail" || before.outcome !== "fail") return null;
  const error = now.error?.trim();
  if (!error || !before.error?.trim() || normaliseError(error) !== normaliseError(before.error)) return null;
  const start = now.inputCommit;
  const head = input.head ?? now.outputCommit;
  if (!start || !head || !same(start, head)) return null;
  const left = before.outputCommit ?? before.inputCommit;
  if (!left || !same(left, start)) return null;
  return `stuck: ${now.stage} failed the same way twice and the branch did not change, so another run would end the same way: ${error.slice(0, 300)}`;
}
