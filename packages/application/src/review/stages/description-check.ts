// The change against the PR's own description, checked by the description_met decision: does the diff show every change the description names,
// and no significant change beside them? A confident mismatch becomes a question on a changed line (a finding needs one), with no line comment:
// the review's body says it. A PR with no description gets a suggestion to write one, and no decision is asked.
import { type DecisionOverrides, type Finding, PACKS, applyPolicy } from "@hardness/contracts";

import { type Decide, judgeCheck } from "@application/verify/stages/check-decide.ts";
import { anchorOf, excerptFor } from "./criteria-check.ts";
import type { DiffFile } from "./review-diff.ts";

/** What came of the check: `none` is a PR with no description, `unsure` an answer under the bar, `unchecked` no answer at all. */
export type DescriptionResult = "matches" | "missing" | "undeclared" | "none" | "unsure" | "unchecked";

export interface DescriptionDeps {
  /** description_met on a check context; null checks nothing. Read at call time. */
  decide: Decide | null;
  decisions?: Record<string, DecisionOverrides>;
  log?: (line: string) => void;
}

/** As much of a description as the decision reads. */
const BODY_CAP = 3000;
/** Under this many characters a description says nothing a change can be checked against. */
const MIN_BODY = 10;
const FILES_CAP = 200;

const TEXT: Record<"missing" | "undeclared" | "none", { severity: Finding["severity"]; title: string; body: string }> = {
  missing: { severity: "question", title: "The diff does not show all that the description says", body: "The description of this pull request names a change that the diff does not show. Is it in another pull request, or is the description out of date?" },
  undeclared: { severity: "question", title: "The diff changes more than the description says", body: "The diff makes a change of its own that the description of this pull request does not mention. Is it meant to be part of this pull request?" },
  none: { severity: "suggestion", title: "The pull request has no description", body: "Say what this pull request changes and why, so a reviewer can check the change against it." },
};

export async function checkDescription(deps: DescriptionDeps, input: { title: string; body: string | null; files: readonly DiffFile[]; repoPath: string | null }): Promise<{ result: DescriptionResult; findings: Finding[] }> {
  const anchor = anchorOf(input.files);
  const found = (result: "missing" | "undeclared" | "none", confidence: number): { result: DescriptionResult; findings: Finding[] } => ({
    result,
    findings: anchor ? [{ path: anchor.path, line: anchor.line, severity: TEXT[result].severity, title: TEXT[result].title, body: TEXT[result].body, confidence }] : [],
  });
  const body = (input.body ?? "").trim();
  if (body.length < MIN_BODY) return found("none", 1);
  const capped = body.slice(0, BODY_CAP);
  const { excerpt, partial } = excerptFor(input.files, `${input.title}\n${capped}`);
  const files = [...input.files].sort((a, b) => b.additions + b.deletions - (a.additions + a.deletions)).slice(0, FILES_CAP).map((f) => ({ path: f.path, additions: f.additions, deletions: f.deletions }));
  const overrides = deps.decisions ?? {};
  const { answer } = await judgeCheck(deps.decide, "description_met", { kind: "description", description: { title: input.title, body: capped, files, excerpt, partial } }, input.repoPath, overrides, deps.log);
  if (!answer) return { result: "unchecked", findings: [] };
  if (applyPolicy(PACKS.description_met, answer, overrides.description_met).verdicts.match !== "proceed") return { result: "unsure", findings: [] };
  const match = answer.match as { choice?: unknown; confidence?: unknown } | undefined;
  if (match?.choice !== "missing" && match?.choice !== "undeclared") return { result: "matches", findings: [] };
  return found(match.choice, typeof match.confidence === "number" ? match.confidence : 0.8);
}

/** What the review's body says of the description: one sentence for a mismatch or a missing one, nothing otherwise. */
export function descriptionLine(result: DescriptionResult | undefined): string {
  if (result === "missing") return "Description: it names a change that the diff does not show.";
  if (result === "undeclared") return "Description: the diff changes more than it says.";
  if (result === "none") return "Description: the pull request has none.";
  return "";
}
