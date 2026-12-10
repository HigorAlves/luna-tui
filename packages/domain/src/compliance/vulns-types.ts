import type { VulnLane } from "@hardness/contracts";

/** One row of `GET /compliance/vulns`. */
export interface VulnRow {
  repo: string;
  key: string;
  severity: "critical" | "high" | "medium" | "low";
  lane: VulnLane;
  deadline: string;
  /** Null for an alert that the safety screen holds: it has no card. */
  cardId: string | null;
  overdue: boolean;
  /** `held` when the safety screen holds the alert text, so it has no card. Absent for an alert with a card. */
  state?: "held";
}
