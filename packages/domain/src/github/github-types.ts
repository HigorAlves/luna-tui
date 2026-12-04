/** One check on a ref, in the states ci_watch keys on (uppercase, GitHub's own vocabulary). */
export interface Check {
  name: string;
  state: string;
  link: string | null;
  /** When the check began and ended (ISO), where the host reports it; a status has neither. CI watch sizes the wait for a re-run from them. */
  startedAt?: string | null;
  completedAt?: string | null;
}

export interface GhIssue {
  number: number;
  title: string;
  body: string | null;
  url: string;
  /** Its labels' names, for triage_signals; absent when the adapter did not read them. */
  labels?: string[];
  /** GitHub's `author_association` of whoever opened it; absent when the adapter did not read it (the card then counts as untrusted). */
  authorAssociation?: string;
  /** The login that opened it; absent when the adapter did not read it. */
  author?: string;
  /** Its newest comments, oldest first; absent when the adapter did not read them. `mine` marks the machine's own. */
  comments?: Array<{ author: string; body: string; at: string; mine?: boolean }>;
}

/** A PR merged in a window, with the facts a change record is computed from. */
export interface MergedPr {
  number: number;
  title: string;
  url: string;
  body: string;
  author: string | null;
  mergedBy: string | null;
  mergedAt: string;
  mergeSha: string | null;
  baseRef: string;
  headRef: string;
  /** The PR's last commit; null when GitHub names none. */
  headSha: string | null;
  closingIssues: Array<{ number: number; url: string }>;
  reviews: Array<{ author: string | null; state: "APPROVED" | "CHANGES_REQUESTED" | "COMMENTED" | "DISMISSED" | "PENDING"; commitId: string | null; submittedAt: string | null }>;
}

/** A push a ruleset evaluated and let through because the actor may bypass it. */
export interface RuleBypass {
  /** `refs/heads/<branch>` */
  ref: string;
  actor: string | null;
  at: string;
  afterSha: string | null;
  ruleSuiteId: number;
}

export type RepoPermission = "admin" | "maintain" | "write" | "triage" | "read";

/** One bypass entry of a repository's ruleset (its own or one inherited from the org). */
export interface RulesetBypassActor {
  ruleset: string;
  /** GitHub's `actor_type`: `Team`, `Integration`, `RepositoryRole`, `OrganizationAdmin`, `DeployKey`. */
  actorType: string;
  actorId: number | null;
  actorName: string | null;
  /** `always` or `pull_request` (GitHub's `bypass_mode`). */
  mode: string;
}
