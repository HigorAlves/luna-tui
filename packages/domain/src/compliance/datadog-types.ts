export interface DdIncident {
  id: string;
  publicId: number;
  title: string;
  /** `active` | `stable` | `resolved` … */
  state: string;
  /** `SEV-1` … `SEV-5`, `UNKNOWN`. */
  severity: string | null;
  customerImpacted: boolean;
  created: string;
  modified: string;
}

export interface DdMonitorGroup {
  monitorId: number;
  monitorName: string;
  /** `service:api,env:prod`, or `*` for a monitor without groups. */
  group: string;
  /** `Alert` | `Warn` | `No Data`. */
  status: string;
  /** The monitor's priority, 1 (highest) to 5, or null. */
  priority: number | null;
  lastTriggered: string | null;
}
