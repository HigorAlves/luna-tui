import type { VulnLane } from "@hardness/contracts";

const DEADLINE_DAYS = { critical: 7, high: 30, medium: 90, low: 180 } as const;

/** The deadline when no policy gives one: the alert's creation date plus 7, 30, 90 or 180 days, by its severity, as YYYY-MM-DD. */
export function defaultDeadline(severity: keyof typeof DEADLINE_DAYS, createdAt: string, today: string): string {
  const from = Date.parse(createdAt);
  const at = new Date(Number.isNaN(from) ? Date.parse(`${today}T00:00:00Z`) : from);
  at.setUTCDate(at.getUTCDate() + DEADLINE_DAYS[severity]);
  return at.toISOString().slice(0, 10);
}

const majorOf = (version: string): string | null => /^\s*v?(\d+)/.exec(version)?.[1] ?? null;

/** The major version of the range's one lower bound. Null for no lower bound, for several, or for a union of ranges: the installed version is then unknown. */
function lowerMajor(range: string): string | null {
  if (range.includes("||")) return null;
  const bounds = [...range.matchAll(/(?<![<>=!~^])(?:>=|>|=)\s*(v?\d[^\s,]*)/g)].map((m) => m[1]!);
  return bounds.length === 1 ? majorOf(bounds[0]!) : null;
}

/**
 * The lane of an alert, by the role's rules: critical is hold; a patched version in the lower bound's major version is fast; all else is full.
 * `needsDecision` is the model's reading of the text: the fix needs a choice that only the person can make.
 */
export function vulnLane(alert: { source: "dependabot" | "code_scanning"; severity: "critical" | "high" | "medium" | "low"; vulnerableRange: string | null; patchedVersion: string | null; needsDecision: boolean }): VulnLane {
  if (alert.severity === "critical" || alert.needsDecision) return "hold";
  if (alert.source !== "dependabot" || alert.vulnerableRange === null || alert.patchedVersion === null) return "full";
  const lower = lowerMajor(alert.vulnerableRange);
  return lower !== null && lower === majorOf(alert.patchedVersion) ? "fast" : "full";
}
