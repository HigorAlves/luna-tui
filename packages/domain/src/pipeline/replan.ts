// The evidence a plan found wrong in Build, Verify or review goes back to the planner with. The reviewer's thread and a failing run's
// output are other people's and a model's text: data, never instruction. The thread goes through `postable()` (capped at 1,500), the
// output's tail through `safe()` (capped at 2,000), the reason and the findings (title and body) flattened and capped.
import type { PlanContext } from "@hardness/contracts";

import { safe } from "@domain/shared/sanitize/safe.ts";
import { postable } from "@domain/shared/postable.ts";

export const REPLAN_THREAD_CAP = 1500;
export const REPLAN_OUTPUT_CAP = 2000;
const REASON_CAP = 500;
/** A finding as `path:line title: body`, flattened: the body is the reviewer's explanation, which the planner needs to re-plan. */
const FINDING_CAP = 400;
const MAX_FINDINGS = 10;
/** A review's requests kept for the planner: each capped like one thread, and at most this many. */
const MAX_REQUESTS = 60;

type Replan = NonNullable<PlanContext["replan"]>;

/** What the raising stage's last `stage.finished` row says: its detail (`error`, `output` or `summary`, and the thread for a review) and its findings. */
export interface FinishedFacts {
  detail?: Record<string, unknown> | null;
  findings?: unknown;
}

const text = (value: unknown): string | undefined => (typeof value === "string" && value.trim() ? value : undefined);

export function replanOf(input: { raisedBy: string; reason: string; finished: FinishedFacts | null }): Replan {
  const detail = input.finished?.detail ?? {};
  const from = text(detail.output) ? "output" : text(detail.error) ? "error" : text(detail.summary) ? "summary" : undefined;
  const raw = from ? text(detail[from]) : undefined;
  const thread = text(detail.thread);
  const findings = (Array.isArray(input.finished?.findings) ? input.finished!.findings : Array.isArray(detail.findings) ? detail.findings : [])
    .flatMap((f) => {
      const row = f as { title?: unknown; path?: unknown; line?: unknown; body?: unknown };
      const title = text(row.title);
      if (!title) return [];
      const where = typeof row.path === "string" ? `${row.path}${typeof row.line === "number" && row.line > 0 ? `:${row.line}` : ""} ` : "";
      const body = text(row.body);
      return [safe(`${where}${title}${body ? `: ${body}` : ""}`).slice(0, FINDING_CAP)];
    })
    .slice(0, MAX_FINDINGS);
  // A run from before `requests` existed kept a whole review as one thread, a block per request with a blank line between: read them back out.
  const blocks = !Array.isArray(detail.requests) && thread ? thread.split(/\n{2,}/).filter((b) => b.trim() !== "") : [];
  const requests = (Array.isArray(detail.requests) ? detail.requests : blocks.length > 1 ? blocks : []).flatMap((r) => (text(r) ? [postable(r as string, REPLAN_THREAD_CAP)] : [])).filter(Boolean).slice(0, MAX_REQUESTS);
  return {
    raised_by: input.raisedBy,
    reason: safe(input.reason).slice(0, REASON_CAP),
    ...(raw && from ? { output: safe(raw.slice(-REPLAN_OUTPUT_CAP)).slice(-REPLAN_OUTPUT_CAP), outputFrom: from } : {}),
    ...(findings.length ? { findings } : {}),
    ...(thread ? { thread: postable(thread, REPLAN_THREAD_CAP) } : {}),
    ...(requests.length ? { requests } : {}),
  };
}
