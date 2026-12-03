export interface SentryIssue {
  id: string;
  /** `API-GATEWAY-3F`. */
  shortId: string;
  title: string;
  culprit: string;
  /** `fatal` | `error` | `warning` | `info` | `debug` … */
  level: string;
  /** `unresolved` | `resolved` | `ignored` … */
  status: string;
  /** Events seen. */
  count: number;
  userCount: number;
  firstSeen: string;
  lastSeen: string;
  permalink: string;
  /** The project's slug. */
  project: string;
}
