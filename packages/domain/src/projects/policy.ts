// A repo's own say over the pipeline. The policy shape is shared by its settings (luna-config.ts, luna.yaml's keys) and `PIPELINE.md` (parsed here,
// deprecated: its front matter only ever set the knobs below, and a repository that has only that file has it imported once into its settings,
// `settingsOfPolicyFile`). Pure: parsing only.
import { type CheckSpec, type DecisionOverrides, type EngineBudgets, FACTORY_DEFAULTS, type FactoryConfig, type ComplianceRegime, type DesignConfig, type ServiceSpec, type PackId, type StageEfforts, type StageEngines } from "@hardness/contracts";

import type { SandboxBounds } from "@domain/shared/sandbox-bounds.ts";
import type { SlaTargets } from "@domain/inbox/sla.ts";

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
  /** Approve a plan by itself after this many minutes, when it is low risk and every check proceeded; null (`off`) keeps every plan waiting for you. */
  autoApprovePlanMinutes: number | null;
  /** Running tasks this repo may hold at once; null defers to MACHINE_MAX_PER_REPO. */
  maxConcurrent: number | null;
  /** Keep test_design's cases away from the implementer, so it cannot overfit to them. */
  holdoutCases: boolean;
  /** What the gate_resolve decision may do at a stop: nothing (`off`), retry or grant one command for one run (`safe`), or also plan again (`wide`). */
  autoResolve: "off" | "safe" | "wide";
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

/** A repo that says nothing about `auto_approve_plan_minutes` gets this. */
export const DEFAULT_AUTO_APPROVE_PLAN_MINUTES = 10;

export const DEFAULT_POLICY: Policy = {
  qa: "web",
  monthlyBudgetUsd: null,
  autoApprovePlanMinutes: DEFAULT_AUTO_APPROVE_PLAN_MINUTES,
  maxConcurrent: null,
  holdoutCases: false,
  autoResolve: "safe",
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

const positiveInt = (key: string, raw: string): number => {
  const value = Number(raw);
  if (!Number.isInteger(value) || value <= 0) throw new PolicyParseError(`${key} must be a positive integer, got "${raw}"`);
  return value;
};

const positiveUsd = (key: string, raw: string): number => {
  const value = Number(raw);
  if (!Number.isFinite(value) || value <= 0) throw new PolicyParseError(`${key} must be a positive amount in USD, got "${raw}"`);
  return value;
};

const bool = (key: string, raw: string): boolean => {
  if (raw === "true") return true;
  if (raw === "false") return false;
  throw new PolicyParseError(`${key} must be true or false, got "${raw}"`);
};

/** The front matter between the first two `---` lines, as (line number, key, value) rows. */
function frontMatter(text: string): Array<{ line: number; key: string; value: string }> {
  const lines = text.split("\n");
  if (lines[0]?.trim() !== "---") return [];
  const rows: Array<{ line: number; key: string; value: string }> = [];
  for (let i = 1; i < lines.length; i++) {
    const raw = lines[i]!;
    const trimmed = raw.trim();
    if (trimmed === "---") return rows;
    if (trimmed === "" || trimmed.startsWith("#")) continue;
    const match = /^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.*)$/.exec(trimmed);
    if (!match) throw new PolicyParseError(`line ${i + 1}: expected key: value, got "${trimmed}"`);
    rows.push({ line: i + 1, key: match[1]!, value: match[2]!.trim() });
  }
  return rows;
}

const qaTarget = (key: string, raw: string): QaTarget => {
  const [name, baseUrl, credential, ...rest] = raw.split(/\s+/).filter(Boolean);
  if (!name || !baseUrl || rest.length > 0) throw new PolicyParseError(`${key} must be "<name> <base url> [credential ref]", got "${raw}"`);
  if (!/^https?:\/\//.test(baseUrl)) throw new PolicyParseError(`${key}: base url must start with http:// or https://, got "${baseUrl}"`);
  if (credential && !/^env:[A-Z_][A-Z0-9_]*$/.test(credential)) throw new PolicyParseError(`${key}: credential must be a reference like env:QA_PASSWORD, never a value`);
  return { name, baseUrl, credential: credential ?? null };
};

/** The policy a PIPELINE.md declares; unknown keys are ignored, a bad value throws. */
export function parsePolicy(text: string): Policy {
  const policy: Policy = { ...DEFAULT_POLICY, qaTargets: [], services: {}, toolchains: {}, sla: {}, engines: {}, engineBudgets: {}, decisions: {}, freeze: [], factory: structuredClone(FACTORY_DEFAULTS) };
  for (const { key, value } of frontMatter(text)) {
    switch (key) {
      case "qa":
        if (value !== "web" && value !== "none") throw new PolicyParseError(`qa must be web or none, got "${value}"`);
        policy.qa = value;
        break;
      case "monthly_budget_usd":
        policy.monthlyBudgetUsd = positiveUsd(key, value);
        break;
      case "auto_approve_plan_minutes":
        policy.autoApprovePlanMinutes = value === "off" ? null : positiveInt(key, value);
        break;
      case "max_concurrent":
        policy.maxConcurrent = positiveInt(key, value);
        break;
      case "holdout_cases":
        policy.holdoutCases = bool(key, value);
        break;
      case "qa_target":
        policy.qaTargets.push(qaTarget(key, value));
        break;
      default:
        break;
    }
  }
  return policy;
}

/** A PIPELINE.md's keys as settings values (luna.yaml's keys), for its one import: only what the file sets. A bad value throws, naming the key. */
export function settingsOfPolicyFile(text: string): Record<string, unknown> {
  const parsed = parsePolicy(text);
  const policy: Record<string, unknown> = {};
  if (parsed.qa !== DEFAULT_POLICY.qa) policy.qa = parsed.qa;
  if (parsed.monthlyBudgetUsd !== null) policy.monthly_budget_usd = parsed.monthlyBudgetUsd;
  if (parsed.autoApprovePlanMinutes !== DEFAULT_POLICY.autoApprovePlanMinutes) policy.auto_approve_plan_minutes = parsed.autoApprovePlanMinutes ?? "off";
  if (parsed.maxConcurrent !== null) policy.max_concurrent = parsed.maxConcurrent;
  if (parsed.holdoutCases) policy.holdout_cases = true;
  const out: Record<string, unknown> = {};
  if (Object.keys(policy).length > 0) out.policy = policy;
  if (parsed.qaTargets.length > 0) out.qa_targets = parsed.qaTargets.map((t) => ({ name: t.name, url: t.baseUrl, ...(t.credential ? { credential: t.credential } : {}) }));
  return out;
}
