// The scan (RFC 0012): one tool call in, the findings out. Pure: no file, process or network access, so the same call always gives the same answer.
// The rules are in scan-rules.ts; the ticket's hosts come from hosts.ts. The machine never runs the scan: it receives findings only.
import type { GuardFinding } from "@hardness/contracts";

import { RULES, SCAN_FAILED, SEVERITY_RANK, type ScanCall, type ScanContext, derive, factsOf } from "./scan-rules.ts";

export type { ScanCall, ScanContext } from "./scan-rules.ts";

/** `blocked`: a finding is at or above the bar. `suspicious`: a finding of medium or more, all below the bar. `clean`: nothing, or only low findings, which are kept for the record. */
export type ScanVerdict = "clean" | "suspicious" | "blocked";

export interface ScanResult {
  verdict: ScanVerdict;
  /** At most 10, the most serious first. Titles are fixed words. */
  findings: GuardFinding[];
}

const MAX_FINDINGS = 10;

function verdictOf(findings: GuardFinding[], ctx: ScanContext): ScanVerdict {
  if (findings.some((f) => SEVERITY_RANK[f.severity] >= SEVERITY_RANK[ctx.blockSeverity])) return "blocked";
  return findings.some((f) => SEVERITY_RANK[f.severity] >= SEVERITY_RANK.medium) ? "suspicious" : "clean";
}

/** Scans one call. Never throws: a fault is one critical finding, `luna.guard.scan_failed`. */
export function scanCall(call: ScanCall, ctx: ScanContext): ScanResult {
  try {
    const facts = factsOf(call, ctx);
    const derived = derive(facts);
    const found: GuardFinding[] = [];
    for (const rule of RULES) {
      const severity = rule.find(facts, derived);
      if (severity !== null) found.push({ id: rule.id, severity, title: rule.title });
    }
    const findings = found.sort((a, b) => SEVERITY_RANK[b.severity] - SEVERITY_RANK[a.severity]).slice(0, MAX_FINDINGS);
    return { verdict: verdictOf(findings, ctx), findings };
  } catch {
    return { verdict: "blocked", findings: [SCAN_FAILED] };
  }
}
