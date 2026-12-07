// The label a posted line comment starts with: `[Security]`, `[Bug]`, `[Nit]`. It says at a glance what blocks the merge and what does not.
// The machine adds it from the finding on that line, after every check of the findings: the reviewers write their comments without one.

const LABELS: Record<string, string> = { security: "[Security]", bug: "[Bug]", "api-surface": "[API]", test: "[Test]", suggestion: "[Suggestion]", question: "[Question]", nit: "[Nit]" };
/** The severities that request changes. */
export const BLOCKING: ReadonlySet<string> = new Set(["bug", "security", "api-surface", "test"]);

/** The label of a finding of this severity; a compliance finding has its own two. Null for a severity nobody labels. */
export function labelOf(severity: string, compliance = false): string | null {
  if (!(severity in LABELS)) return null;
  if (compliance) return BLOCKING.has(severity) ? "[Compliance Blocker]" : "[Compliance]";
  return LABELS[severity]!;
}

/** `body` behind its label. A comment on a line with no finding has none, and a body that already starts with the label keeps its own. */
export function labelComment(body: string, severity: string | undefined, compliance = false): string {
  const label = severity === undefined ? null : labelOf(severity, compliance);
  if (!label || body.trimStart().toLowerCase().startsWith(label.toLowerCase())) return body;
  return `${label} ${body}`;
}
