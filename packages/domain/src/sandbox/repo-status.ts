// A repository's state at a glance, for `GET /repos`.
import type { RepoActivity, RunOutcome } from "@hardness/contracts";

const IDLE_MS = 30 * 86_400_000;
const FAILING_RUNS = 3;

export interface RepoStatusInput {
  /** A base image or a Dockerfile waits for a person. */
  approvalPending: boolean;
  /** The image build or the graph build failed last. */
  buildFailed: boolean;
  /** The last finished runs, oldest first. */
  recent: readonly RunOutcome[];
  lastRunAt: Date | null;
  now: Date;
}

export function repoStatus(input: RepoStatusInput): RepoActivity["status"] {
  if (input.approvalPending) return "needs_you";
  const last = input.recent.slice(-FAILING_RUNS);
  if (input.buildFailed || (last.length === FAILING_RUNS && last.every((outcome) => outcome === "failed"))) return "failing";
  if (input.lastRunAt === null || input.now.getTime() - input.lastRunAt.getTime() > IDLE_MS) return "idle";
  return "ready";
}
