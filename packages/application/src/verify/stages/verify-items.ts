// What a failed Verify run says is wrong, as stable keys the transition compares round by round (`verifyProgress`): each blocker and
// should-fix finding, each failing line of a failed check (made comparable, so a measured value does not make it new), each unmet case.
// A check that died of the environment is no item: Build cannot fix it, so it never counts against the card.
import { type Finding, findingId, severityOf } from "@hardness/contracts";

import type { StageResult } from "@application/shared/ports.ts";

import { failingLinesOf } from "./sweep-baseline.ts";
import { environmentalSignature } from "./sweep.ts";

/** Failing lines kept per check: enough to tell one failure from another, never a whole log. */
const LINES_PER_CHECK = 20;

/** The checks step turns each failed check into a finding like this (verify.ts): no place, `<name> failed`, the output's tail as its body. */
const checkNameOf = (f: Finding): string | null => (f.severity === "test" && f.path === "" && f.title.endsWith(" failed") ? f.title.slice(0, -" failed".length) : null);

interface Case {
  ok?: unknown;
  title?: unknown;
}

const unmetTitles = (detail: Record<string, unknown> | undefined): string[] =>
  (Array.isArray(detail?.cases) ? (detail.cases as Case[]) : []).filter((c) => c?.ok === false && typeof c.title === "string" && c.title.trim() !== "").map((c) => (c.title as string).trim());

export function verifyItemsOf(result: StageResult): { items: string[]; envOnly: boolean } {
  const items = new Set<string>();
  let environment = false;
  // The pack runner reports findings at the result's top level; a stub or an older result may carry them inside detail.
  const findings = result.findings ?? (Array.isArray(result.detail?.findings) ? (result.detail.findings as Finding[]) : []);
  for (const f of findings) {
    const name = checkNameOf(f);
    if (name !== null) {
      if (environmentalSignature(1, f.body, false) !== null) {
        environment = true;
        continue;
      }
      const lines = [...new Set(failingLinesOf(f.body))].slice(0, LINES_PER_CHECK);
      if (lines.length === 0) items.add(`check:${name}`);
      for (const line of lines) items.add(`check:${name}:${line}`);
      continue;
    }
    if (severityOf(f.severity) === "nit") continue;
    items.add(`finding:${f.id ?? findingId(f)}`);
  }
  for (const title of unmetTitles(result.detail)) items.add(`case:${title}`);
  const list = [...items].sort();
  return { items: list, envOnly: list.length === 0 && environment };
}

/** Verify's unmet cases as findings, so the fix round reads exactly which ones do not hold. */
export function unmetCaseFindings(detail: Record<string, unknown> | undefined): Finding[] {
  return unmetTitles(detail).map((title) => ({
    path: "",
    line: 0,
    start_line: null,
    severity: "should_fix",
    category: "tests",
    title: `Unmet case: ${title}`,
    body: "Verify checked this case against the change and it does not hold. Make it hold.",
    suggestion_code: null,
    confidence: 1,
  }));
}
