// A criterion a whole-repository command satisfies ("the lint passes", "type checks pass for the whole repo") is proved by the machine's own check of
// that kind, which runs after the review, not by the reviewer running the command. The reviewer marks the result `proved_by: "machine_checks"` and names the
// check (`check`); once the checks have run, this ties the result to what that check did: a failed check is a failed criterion, whatever the reviewer wrote.
// Pure.
import type { Finding } from "@hardness/contracts";

/** What a check came to in this run. `base`: it failed, and fails on the base the same way (not the change's). `flaky`: it failed, and passed when run again. */
export type CheckStatus = "passed" | "failed" | "base" | "flaky" | "not_run" | "unknown";

export interface MachineProof {
  title: string;
  check: string | null;
  status: CheckStatus;
}

interface Row {
  title?: unknown;
  criterion?: unknown;
  outcome?: unknown;
  proved_by?: unknown;
  check?: unknown;
}

/** The results with each one the machine proves tied to its check, what was found of each, and a should_fix finding (never a blocker: the check did not
 *  say the criterion is unmet, it did not speak) for a result whose check did not run, is not a check the repository has, or was not named. */
export function tieToChecks(results: readonly unknown[], statusOf: (check: string) => CheckStatus): { results: unknown[]; proof: MachineProof[]; findings: Finding[] } {
  const proof: MachineProof[] = [];
  const findings: Finding[] = [];
  const tied = results.map((entry) => {
    const row = entry as Row;
    if (!entry || typeof entry !== "object" || row.proved_by !== "machine_checks") return entry;
    const title = typeof row.title === "string" ? row.title : "(untitled)";
    const check = typeof row.check === "string" && row.check.trim() !== "" ? row.check.trim() : null;
    const status: CheckStatus = check === null ? "unknown" : statusOf(check);
    proof.push({ title, check, status });
    if (status === "failed") return { ...(entry as object), outcome: "fail" };
    if (status === "not_run" || status === "unknown") {
      findings.push({
        path: "",
        line: 0,
        start_line: null,
        severity: "should_fix",
        category: "missing_criterion",
        title: `"${title}" was left to the machine's checks, which did not prove it`,
        body: check === null ? "The review marked it as proved by the machine's checks without naming one." : `The review named the check "${check}", which ${status === "not_run" ? "did not run in this pass" : "is not one of this repository's checks"}.`,
        suggestion_code: null,
        confidence: 1,
        // About the review's own proof, not the code: the report keeps it, Build is not asked to fix it.
        review_note: true,
      });
    }
    return entry;
  });
  return { results: tied, proof, findings };
}
