// A repo's own say over the pipeline: the policy its settings mean (luna-config.ts reads them). Pure.
import { type CheckSpec, type DecisionOverrides, type EngineBudgets, FACTORY_DEFAULTS, type FactoryConfig, type ComplianceRegime, type DesignConfig, type ServiceSpec, type PackId, type StageEfforts, type StageEngines } from "@hardness/contracts";

import type { SandboxBounds } from "./sandbox-bounds.ts";
import type { SlaTargets } from "./sla.ts";

/** How a repo's tasks talk to Jira, after its luna.yaml `jira` block (luna-config.ts validates it). */
export interface JiraPolicy {
  /** The Jira site the repository's settings name; null leaves it to the only site the machine has. */
  site?: string | null;
  /** The project `J` creates issues in and intake's default; null when the repo names none. */
  project: string | null;
  intake: { jql: string; everySecs: number } | null;
  /** Task state to the Jira status name the issue moves to on entering it; only known states survive parsing. */
  on: Partial<Record<string, string>>;
  comments: "none" | "milestones" | "gates";
  /** Per task state, the Jira fields to set with the transition; values may use `{pr_url}`, `{task_id}`, `{branch}`, `{board_url}`. */
  fields: Partial<Record<string, Record<string, string>>>;
  /** The branch pattern for a linked task: `{type}`, `{key}`, `{slug}`, `{route}`, `{id}`. */
  branch: string;
}

export const DEFAULT_JIRA_BRANCH = "{type}/{key}";
export const DEFAULT_JIRA_COMMENTS: JiraPolicy["comments"] = "milestones";

export interface Policy {
  /** `web` runs the e2e stage when the change renders something; `none` never runs it. */
  qa: "web" | "none";
  /** Spend ceiling for this repo over the calendar month; null means none. */
  monthlyBudgetUsd: number | null;
  /** Approve a triage plan by itself after this many minutes, when triage reports high
   *  confidence and no risk; null keeps every plan waiting for you. */
  autoApprovePlanMinutes: number | null;
  /** Running tasks this repo may hold at once; null defers to MACHINE_MAX_PER_REPO. */
  maxConcurrent: number | null;
  /** Keep test_design's cases away from the implementer, so it cannot overfit to them. */
  holdoutCases: boolean;
  /** Keep a Graphify code graph of this repo for its stages (luna.yaml `policy.graph`, default on). */
  graph: boolean;
  /** Where the e2e stage may drive the app, besides the dev server it boots itself. */
  qaTargets: QaTarget[];
  /** The repo's own checks (luna.yaml); null means detect them from the tree. */
  checks: CheckSpec[] | null;
  /** Services run beside every stage and check container, by hostname. */
  services: Record<string, ServiceSpec>;
  /** What the repo says it builds with, by tool; recorded by setup, read by nothing yet. */
  toolchains: Record<string, string>;
  /** The repo's Jira block; null when it has none (its tasks still link by hand, nothing syncs). */
  jira: JiraPolicy | null;
  /** The repo's SLA targets; a field left undefined falls back to the machine's env defaults. */
  sla: Partial<SlaTargets>;
  /** The engine a pack runs on in this repo, over its default (luna.yaml `engines`). */
  engines: StageEngines;
  /** The effort a pack runs at in this repo, over its default (luna.yaml `effort`); absent, every pack's own. */
  effort?: StageEfforts;
  /** The turns and minutes a pack gets in this repo (luna.yaml `limits`), over its default and the size scaling; absent, none. */
  limits?: Partial<Record<PackId, { maxTurns?: number; minutes?: number }>>;
  /** The regimes this repo answers to (luna.yaml `compliance`); absent, none, and the compliance review does not run. */
  compliance?: ComplianceRegime[];
  /** The designer agents here (luna.yaml `design`, RFC 0013): `off`, or the machine's MCP servers narrowed by name. */
  design?: DesignConfig;
  /** Monthly caps on this repo's stage runs by engine or credential (luna.yaml `budget.engines`). */
  engineBudgets: EngineBudgets;
  /** The repo's own confidence bars per decision pack, per question (luna.yaml `policy.decisions`), over the pack's. */
  decisions: Record<string, DecisionOverrides>;
  /** Days the local Evidence Pack store keeps a task's media (luna.yaml `evidence.retention_days`); 0 keeps it for good, null defers to the machine's retention. */
  evidenceRetentionDays: number | null;
  /** Windows in which the machine merges nothing (luna.yaml `freeze`). */
  freeze: Freeze[];
  /** The v2.2 diagram's sections over its defaults (luna.yaml `dedup`, `triage`, ... `ship`). Keys wave 8 reads are named in CONSUMED_FROM; the others are defined for the wave that reads them. */
  factory: FactoryConfig;
  /** What the machine's sandbox policy changed in `factory.sandbox` (and the seccomp profile it names); absent when the store has no machine policy. */
  bounds?: SandboxBounds;
}

/** A window in which nothing merges: ISO instants and why. */
export interface Freeze {
  from: string;
  to: string;
  reason: string;
}

/** `qa_target: <name> <base url> [credential ref]`, one line per target; the ref is `env:NAME`. */
export interface QaTarget {
  name: string;
  baseUrl: string;
  credential: string | null;
  /** False when the target must not be driven twice (luna.yaml `reentrant`); absent means it may be. */
  reentrant?: boolean;
}

export const DEFAULT_POLICY: Policy = {
  qa: "web",
  monthlyBudgetUsd: null,
  autoApprovePlanMinutes: null,
  maxConcurrent: null,
  holdoutCases: false,
  graph: true,
  qaTargets: [],
  checks: null,
  services: {},
  toolchains: {},
  jira: null,
  sla: {},
  engines: {},
  engineBudgets: {},
  decisions: {},
  evidenceRetentionDays: null,
  freeze: [],
  factory: FACTORY_DEFAULTS,
};

export class PolicyParseError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "PolicyParseError";
  }
}
