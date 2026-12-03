import type { VulnLane } from "@hardness/contracts";

/** One row of `GET /compliance/vulns`. */
export interface VulnRow {
  repo: string;
  key: string;
  severity: "critical" | "high" | "medium" | "low";
  lane: VulnLane;
  deadline: string;
  cardId: string;
  overdue: boolean;
}
