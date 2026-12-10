import { existsSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { parse as parseYaml } from "yaml";
import { z } from "zod";

import { type EngineBudgets, type MachinePolicy, MachinePolicySchema, McpServerConfig, RUNNING, type RuntimeId, type TaskState, engineBudgetKeyProblem, hostPatternProblem, machinePolicyProblem, normalizeHostPattern } from "@hardness/contracts";

import { type TracesMode } from "@hardness/application/agents";
import { STATUS_DAYS, type StatusDay } from "@hardness/application/compliance";
import { type RestartPolicy } from "@hardness/application/pipeline";
import { sandboxPolicyNotes } from "@hardness/application/sandbox";
import { DEFAULT_PORT, isLoopback } from "@hardness/adapters/http";
import { DEFAULT_DATABASE_URL } from "@hardness/adapters/persistence";
import { normaliseSite } from "@hardness/domain/compliance";
import { DEFAULT_GATE_SECS, parseDuration } from "@hardness/domain/inbox";

export { DEFAULT_DATABASE_URL, DEFAULT_PORT, sandboxPolicyNotes, STATUS_DAYS };
export type { RestartPolicy, StatusDay };

/** Settings read from the environment. Defaults match compose.dev.yml and herdr's config. */

export interface Config {
  databaseUrl: string;
  port: number;
  /** Interface the API binds to. 127.0.0.1 on the host; 0.0.0.0 inside the compose container. */
  host: string;
  /** The port the host publishes the API on when it differs from `port` (compose maps 4318 to 4317; `MACHINE_PUBLIC_PORT`), so Swagger at `/docs` may call it; null when it is `port`. */
  publicPort: number | null;
  /** The bearer token every API call must carry (`MACHINE_API_TOKEN`, else `~/.config/hardness/machine-api-token`); null asks for none. Required beyond loopback. Never logged. */
  apiToken: string | null;
  /** Run Triage and Implementer as real agents. Off: every stage is a stub. */
  agents: boolean;
  /** The sandbox's network (`MACHINE_EGRESS`, on by default): off, every run joins an ordinary bridge as before the allow-list. `engineHosts` (`MACHINE_EGRESS_ENGINE_HOSTS`) are host patterns added to every agent's engine hosts. The owner's switches: never read from `luna.yaml`. */
  egress: { enabled: boolean; engineHosts: string[]; /** `MACHINE_ENGINE_RELAY` (on by default; always off with egress off): the Claude credential stays in the egress proxy, and a stage holds a placeholder. */ relay: boolean };
  /** Tasks that can be driving a stage at once, across every repo. The rest queue. */
  maxConcurrentTasks: number;
  /** Run slots (`MACHINE_RUN_SLOTS`, 1 to 8, default 1): the commands that test, build or install (an agent's and the machine's own checks) that run at once on this host, RFC 0014. */
  runSlots: number;
  /** Running tasks one repo may hold at once, so it cannot take every slot; null means no cap. */
  maxPerRepo: number | null;
  /** Tasks that may drive one stage at once, e.g. `{ implementing: 2, e2e: 1 }`; a stage not named has no cap. */
  maxPerStage: Record<string, number>;
  /** Docker image for stage containers, built by `runner:build`. */
  runnerImage: string;
  /** Docker image for the e2e stage, with a browser. Used by the QA slices. */
  runnerQaImage: string;
  runnerVideoImage: string;
  /** The Docker image of the stage guard (SafeAgents). `runner:build --guard` builds it, and its label dev.hardness.guard says what it is. */
  runnerGuardImage: string;
  /** The port of the listener the stage guards call for the judge (`MACHINE_GUARD_JUDGE_PORT`, 4319). It binds beyond loopback, because the guards reach it through the egress proxy as host.docker.internal. It takes only a per-run key. */
  guardJudgePort: number;
  /** Task worktrees go in `<worktreesDir>/<repo>/<branch>`, like `herdr worktree`. */
  worktreesDir: string;
  /** Where the GitHub, Jira and Slack credentials stored through the API are kept (`MACHINE_CREDENTIALS_DIR`, a named volume under compose; else `<stateDir>/credentials`). */
  credentialsDir: string;
  /** What this build calls itself (`LUNA_VERSION`); `dev` when it was not said. */
  version: string;
  /** Run inputs, outputs and transcripts. */
  stateDir: string;
  /** Poll GitHub issues carrying `label` in `repos` (`owner/name`) and create tasks. No repos: off. */
  githubPoll: { repos: string[]; intervalMs: number; label: string };
  /** The token every GitHub call uses (`GITHUB_TOKEN`, else `GH_TOKEN`); null means GitHub is off. */
  githubToken: string | null;
  /** Seconds between checks of each repo's default branch for a graph rebuild; null (`MACHINE_GRAPH_INTERVAL=off`) turns the watch off. */
  graphIntervalSecs: number | null;
  /** The PR inbox: poll every open PR involving you. `MACHINE_GITHUB_PRS=off` turns it off. */
  /** The PR inbox and, on its own slower interval, the list of every open PR in the repos you reach. */
  githubPrs: { enabled: boolean; intervalMs: number; allIntervalMs: number };
  /** The ship monitor: how often it reads the shipped PR, and how many days it waits for a merge before asking a person. */
  /** `intervalMs` is null when `MACHINE_SHIP_POLL_INTERVAL` is unset: each repository's `ship.poll_minutes` (five) applies. */
  shipPoll: { intervalMs: number | null };
  /** `owner/name` to the checkout's path, for issues GitHub intake imports. */
  repoMap: Record<string, string>;
  /** Checkouts up to three levels under here are matched to `owner/name` by their origin remote. */
  reposDir: string;
  /** Reply in the thread a task came from (its GitHub issue; Slack when set). `MACHINE_THREAD_REPLIES=off` stops it. */
  threadReplies: boolean;
  /** The board's public address (`MACHINE_PUBLIC_URL`), the only address the machine ever puts in a line it posts outward; null when unset or not an http(s) URL. */
  publicUrl: string | null;
  /** Keep what the person changed or approved in the plan, under the state dir, for evals. `MACHINE_GROUND_TRUTH=off` stops it. */
  groundTruth: boolean;
  /** Fold each run into per-repository facts and tool use, and hand the next run its guard (RFC 0007). `MACHINE_ECONOMY=off` stops it. */
  economy: boolean;
  /** The monthly change-management evidence job (RFC 0008). `MACHINE_COMPLIANCE_EVIDENCE=0` or `off` stops it. */
  complianceEvidence: boolean;
  /** The quarterly GitHub org access review (RFC 0008). `MACHINE_ACCESS_REVIEW=0` or `off` stops it; it also needs `MACHINE_MANAGER_WIKI_REPO`. */
  accessReview: boolean;
  /** Dependabot and code-scanning alerts become cards (RFC 0008, wave 6), checked every 6 hours. `MACHINE_VULN_TRIAGE=0` or `off` stops it. */
  vulnTriage: boolean;
  /** `owner/name` whose wiki holds the org-wide pages (RFC 0008). */
  managerWikiRepo: string | null;
  /** The weekly status report (RFC 0008, wave 7): on by default with a home wiki, `MACHINE_STATUS_REPORT=off` stops it; the channel id its summary goes to and the weekday it is built on. */
  statusReport: { enabled: boolean; slackChannel: string | null; day: StatusDay };
  /** Incidents from Slack, Jira, Sentry and Datadog (RFC 0008, wave 5): `MACHINE_INCIDENTS=off` stops them; the Slack channel id, the Jira JQL and the Jira project for postmortem action items. */
  incidents: { enabled: boolean; slackChannel: string | null; jiraJql: string; jiraProject: string | null };
  /** Keep each decision pack call's context, answer and verdicts under the state dir, for evals (`MACHINE_DECISIONS=off` stops it) and for how many days (`MACHINE_DECISIONS_RETENTION_DAYS`, 365; 0 keeps them) and up to how many megabytes (`MACHINE_DECISIONS_MAX_MB`, 4096; 0 for no cap). */
  decisions: { enabled: boolean; retentionDays: number; maxMb: number };
  /** A Slack bot token and channel: one thread per task is opened there. Both or neither. */
  slack: { token: string; channel: string } | null;
  /** The Slack inbox: your user token, the optional app-level token for Socket Mode, and its knobs. */
  slackInbox: SlackInboxConfig;
  /** Jira Cloud: the site, your Atlassian email and API token. Null means Jira is off (unset, or `MACHINE_JIRA=off`). */
  jira: JiraConfig | null;
  /** False with `MACHINE_JIRA=off`: no Jira loop runs, whatever credential is stored. */
  jiraEnabled: boolean;
  /** Datadog, for incident detection: your API and application keys (both empty when unset), the site and a query appended to the monitor and Error Tracking searches. */
  datadog: DatadogConfig;
  /** Sentry, for incident detection: an auth token and organization, optional project slugs and the address. Null means Sentry is off. */
  sentry: SentryConfig | null;
  /** The ticket SLAs a repo's luna.yaml does not set: the gate target (`MACHINE_SLA_GATE`, 1h) and the cycle target (`MACHINE_SLA_CYCLE`, none), in seconds. */
  sla: { gateSecs: number | null; cycleSecs: number | null };
  /** Days to keep a closed task's events/stage runs before pruning them. 0 disables pruning. */
  retentionDays: number;
  /** Days after a task closes before its worktree is removed and its merged branch deleted. 0 disables it. */
  worktreeRetentionDays: number;
  /** Spend ceiling for one task (sum of its stage runs); null means none. Over it, the task escalates. */
  taskBudgetUsd: number | null;
  /** Spend ceiling over the trailing 24 hours; null means none. Over it, nothing new is claimed. */
  dailyBudgetUsd: number | null;
  /** Runtimes whose engines this machine treats as unavailable (`MACHINE_DISABLE_RUNTIMES`): `eve`,
   *  `jev`; never `claude`, which every pack's default runs on. Read at boot. */
  disabledRuntimes: RuntimeId[];
  /** Monthly caps in USD by engine or credential (`MACHINE_ENGINE_BUDGETS`, `codex=0,openai=20,jev=5`):
   *  at a cap the engine is unavailable until the month turns. Never on Claude. */
  engineBudgets: EngineBudgets;
  /** What happens to a task mid-stage when the machine stops: back to the queue (its stage re-runs
   *  on boot, no approval needed) or escalated for you to resume, as before. */
  restartPolicy: RestartPolicy;
  /** Run traces to a local Laminar (`MACHINE_TRACES`, `LMNR_*`); `{ mode: "off" }` without a key. */
  traces: TracesConfig;
  /** What the owner lets any repository's sandbox ask for (`MACHINE_SANDBOX_POLICY`, default `~/.config/hardness/sandbox.yaml`); the defaults when the file is absent. A repo's luna.yaml stays within it. */
  sandboxPolicy: MachinePolicy;
  /** The MCP servers the machine bridges into stages (`MACHINE_MCP_SERVERS`, default `~/.config/hardness/mcp.yaml`, RFC 0013); none when the file is absent. */
  mcp: McpFile;
}

export interface SlackInboxConfig {
  /** `MACHINE_SLACK_INBOX=off` stops polling; the routes still answer the empty snapshot. */
  enabled: boolean;
  /** The user token (`xoxp-…`) the inbox reads and posts with; null means every call says so. */
  userToken: string | null;
  /** The app-level token (`xapp-…`) for Socket Mode; null leaves the socket off. */
  appToken: string | null;
  intervalMs: number;
  /** `MACHINE_SLACK_MARK_READ=on`: done also moves your read cursor in Slack. */
  markRead: boolean;
  /** The rules file (`<stateDir>/slack-triage.md` unless `MACHINE_SLACK_RULES` says otherwise); created from the template when missing. */
  rulesPath: string;
  /** `MACHINE_SLACK_SCOPE`: `opted_in` (default) reads only the channels and DMs a person opted in; `all` reads what the poll read before wave 17. A machine variable on purpose: a repository's file cannot widen it. */
  scope: "opted_in" | "all";
  /** `HH:MM` local time for the morning digest DM; null means none. */
  digestAt: { hour: number; minute: number } | null;
}

export interface DatadogConfig {
  /** `MACHINE_DATADOG_API_KEY`; empty with the application key means Datadog is off. */
  apiKey: string;
  /** `MACHINE_DATADOG_APP_KEY`. */
  appKey: string;
  /** `MACHINE_DATADOG_SITE`: `datadoghq.com`, `datadoghq.eu`, `us5.datadoghq.com` … */
  site: string;
  /** `MACHINE_DATADOG_SCOPE`: appended to every monitor and Error Tracking query, e.g. `env:prod team:payments`. */
  scope: string;
}

export interface SentryConfig {
  /** `MACHINE_SENTRY_TOKEN`: an auth token with `event:read`, `project:read` and `org:read`. */
  token: string;
  /** `MACHINE_SENTRY_ORG`: the organization's slug. */
  org: string;
  /** `MACHINE_SENTRY_PROJECTS`: project slugs to read; empty reads every project. */
  projects: string[];
  /** `MACHINE_SENTRY_URL`, without a trailing slash: `https://sentry.io`, or a self-hosted address. */
  url: string;
}

export interface JiraConfig {
  /** `https://acme.atlassian.net`, where issue urls point. */
  site: string;
  email: string;
  token: string;
  /** Set for a scoped API token: calls go through `https://api.atlassian.com/ex/jira/<cloudId>`. */
  cloudId: string | null;
  /** When the token expires (`MACHINE_JIRA_TOKEN_EXPIRES`, an ISO date you copy from id.atlassian.com); the machine warns daily in the last two weeks. */
  tokenExpiresAt: string | null;
}

const RESTART_POLICIES: readonly RestartPolicy[] = ["requeue", "escalate"];

/** Where the machine sends run traces (`MACHINE_TRACES`, the `LMNR_*` variables); off without a key. */
export type TracesConfig =
  | { mode: "off" }
  | {
      mode: Exclude<TracesMode, "off">;
      laminar: {
        projectApiKey: string;
        /** Laminar as the machine reaches it: scheme and host, no port. */
        baseUrl: string;
        /** Laminar as a stage container reaches it (`LMNR_STAGE_BASE_URL`): the host's gateway by default. */
        stageBaseUrl: string;
        httpPort: number;
        grpcPort: number;
      };
      /** `MACHINE_TRACES_SLACK_TEXT=on`: a run that reads Slack text is traced like any other. Absent: its trace holds ids and lengths only. */
      slackText?: true;
      /** Said at boot: why the mode is not the default `host` (the collector is not on this computer). Absent otherwise. */
      note?: string;
    };

const TRACES_MODES: readonly TracesMode[] = ["off", "metadata", "host", "full"];
/** The Laminar key's file in `~/.config/hardness`, read when `LMNR_PROJECT_API_KEY` is unset. */
export const LMNR_KEY_FILE = "lmnr-project-api-key";

function optionalPositiveInt(env: NodeJS.ProcessEnv, key: string): number | null {
  const raw = env[key];
  if (raw === undefined || raw === "") return null;
  const value = Number(raw);
  if (!Number.isInteger(value) || value <= 0) throw new Error(`${key} must be a positive integer, got "${raw}"`);
  return value;
}

/** `MACHINE_GRAPH_INTERVAL`: seconds between graph rebuild checks (default 600), or `off`. */
function graphIntervalSecs(env: NodeJS.ProcessEnv): number | null {
  const raw = env.MACHINE_GRAPH_INTERVAL;
  if (raw === undefined || raw === "") return 600;
  if (raw === "off") return null;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 1) throw new Error(`MACHINE_GRAPH_INTERVAL must be a positive integer (seconds) or off, got "${raw}"`);
  return value;
}

/** The runtimes a kill switch may turn off: every pack's default runs on claude, so it stays on. */
const SWITCHABLE: readonly RuntimeId[] = ["eve", "jev"];

/** `MACHINE_DISABLE_RUNTIMES`: a comma list of eve and jev; claude is refused, as is anything else. */
function disabledRuntimes(env: NodeJS.ProcessEnv): RuntimeId[] {
  const names = (env.MACHINE_DISABLE_RUNTIMES ?? "").split(",").map((name) => name.trim()).filter(Boolean);
  for (const name of names) {
    if (name === "claude") throw new Error("MACHINE_DISABLE_RUNTIMES cannot turn off claude: every pack's default engine runs on it");
    if (!SWITCHABLE.includes(name as RuntimeId)) throw new Error(`MACHINE_DISABLE_RUNTIMES lists runtimes (${SWITCHABLE.join(", ")}), got "${name}"`);
  }
  return [...new Set(names)] as RuntimeId[];
}

/** `MACHINE_ENGINE_BUDGETS`: `<engine or credential>=<USD>` pairs, a cap of 0 allowed; never Claude. */
function engineBudgets(env: NodeJS.ProcessEnv): EngineBudgets {
  const caps: EngineBudgets = {};
  for (const pair of (env.MACHINE_ENGINE_BUDGETS ?? "").split(",").map((p) => p.trim()).filter(Boolean)) {
    const match = /^([\w:.-]+)=(\d+(?:\.\d+)?)$/.exec(pair);
    if (!match) throw new Error(`MACHINE_ENGINE_BUDGETS must list <engine or credential>=<USD> pairs, got "${pair}"`);
    const problem = engineBudgetKeyProblem(match[1]!);
    if (problem) throw new Error(`MACHINE_ENGINE_BUDGETS: ${problem}`);
    caps[match[1]!] = Number(match[2]);
  }
  return caps;
}

function optionalUsd(env: NodeJS.ProcessEnv, key: string): number | null {
  const raw = env[key];
  if (raw === undefined || raw === "") return null;
  const value = Number(raw);
  if (!Number.isFinite(value) || value <= 0) throw new Error(`${key} must be a positive amount in USD, got "${raw}"`);
  return value;
}

/** The nearest folder at or above `from` that holds pnpm-workspace.yaml: the repository root, found rather than
 *  counted in `..` levels so moving a package (into apps/, packages/) cannot point it at the wrong folder. */
export function findRepoRoot(from: string): string {
  for (let dir = from; ; dir = dirname(dir)) {
    if (existsSync(join(dir, "pnpm-workspace.yaml"))) return dir;
    if (dirname(dir) === dir) throw new Error(`no pnpm-workspace.yaml at or above ${from}`);
  }
}

/** The repository root, looked up only when a relative `MACHINE_SLACK_RULES` needs it, so loading this module never throws. */
const repoRoot = (): string => findRepoRoot(dirname(fileURLToPath(import.meta.url)));

/** Where the stage guards' judge listens (`MACHINE_GUARD_JUDGE_PORT`). The port is free in the repo's port table: 4317 is the API, 4318 compose's, 5433 Postgres, 5667 and 8000 to 8001 Laminar. */
export const DEFAULT_GUARD_JUDGE_PORT = 4319;
export const DEFAULT_MAX_CONCURRENT_TASKS = 4;
/** Run slots: how many commands that test, build or install run at once on the host (RFC 0014). */
export const DEFAULT_RUN_SLOTS = 1;
export const MAX_RUN_SLOTS = 8;
export const DEFAULT_RETENTION_DAYS = 90;
export const DEFAULT_WORKTREE_RETENTION_DAYS = 1;

/** The API token's file in `~/.config/hardness`, read by the board too. */
export const API_TOKEN_FILE = "machine-api-token";

/** A secret file's content with whitespace removed, or null. */
function secretFileSync(path: string): string | null {
  try {
    return readFileSync(path, "utf8").replace(/\s+/g, "") || null;
  } catch {
    return null;
  }
}

function portFrom(env: NodeJS.ProcessEnv, key: string, fallback: number): number {
  const raw = env[key];
  if (raw === undefined || raw === "") return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 1 || value > 65_535) throw new Error(`${key} must be a port number, got "${raw}"`);
  return value;
}

/** The machine's state dir: `MACHINE_STATE_DIR`, else `~/.local/state/hardness`. The evals' harvest reads decision records from it by the same rule. */
export const stateDirFrom = (env: NodeJS.ProcessEnv, home: string): string => env.MACHINE_STATE_DIR ?? join(home, ".local", "state", "hardness");

/** `MACHINE_TRACES` and the Laminar address and key. Exported for the evals runner, which has no
 *  machine config of its own: `tracesConfig(process.env, homedir())`. */
export function tracesConfig(env: NodeJS.ProcessEnv, home: string): TracesConfig {
  const key = env.LMNR_PROJECT_API_KEY?.trim() || secretFileSync(join(home, ".config", "hardness", LMNR_KEY_FILE));
  const raw = env.MACHINE_TRACES?.trim();
  if (raw !== undefined && raw !== "" && !TRACES_MODES.includes(raw as TracesMode)) throw new Error(`MACHINE_TRACES must be off, metadata, host or full, got "${raw}"`);
  const slackText = env.MACHINE_TRACES_SLACK_TEXT?.trim() || "off";
  if (slackText !== "off" && slackText !== "on") throw new Error(`MACHINE_TRACES_SLACK_TEXT must be off or on, got "${slackText}"`);
  if (raw === "off") return { mode: "off" };
  // `host` keeps contexts, answers and transcripts: it is the default only where the collector is on this computer. A hosted one
  // gets `metadata` until the owner asks for more with MACHINE_TRACES.
  const baseUrl = key ? hostUrlOf(env, "LMNR_BASE_URL", "http://localhost") : "http://localhost";
  const local = isLocalCollector(baseUrl);
  const mode = (raw || (key ? (local ? "host" : "metadata") : "off")) as TracesMode;
  if (mode === "off") return { mode };
  if (!key) throw new Error(`MACHINE_TRACES=${mode} needs a Laminar project key: set LMNR_PROJECT_API_KEY or put one in ~/.config/hardness/${LMNR_KEY_FILE}`);
  const note = !raw && !local ? `traces default to metadata, not host: the collector at ${baseUrl} is not on this computer (set MACHINE_TRACES=host to send contexts, answers and transcripts there)` : undefined;
  return {
    mode,
    laminar: {
      projectApiKey: key,
      baseUrl,
      stageBaseUrl: hostUrlOf(env, "LMNR_STAGE_BASE_URL", "http://host.docker.internal"),
      httpPort: portFrom(env, "LMNR_HTTP_PORT", 8000),
      grpcPort: portFrom(env, "LMNR_GRPC_PORT", 8001),
    },
    ...(slackText === "on" ? { slackText: true as const } : {}),
    ...(note ? { note } : {}),
  };
}

function hostUrlOf(env: NodeJS.ProcessEnv, name: string, fallback: string): string {
  const value = (env[name]?.trim() || fallback).replace(/\/+$/, "");
  if (!/^https?:\/\/[^/:\s]+$/.test(value)) throw new Error(`${name} must be a scheme and host without a port, like ${fallback}, got "${env[name]}"`);
  return value;
}

/** The compose service that runs the collector next to the machine. */
export const COMPOSE_COLLECTOR_HOST = "lmnr-app";

/** Whether the collector's address is this computer: loopback, `localhost`, or the compose service name the configuration documents. */
export function isLocalCollector(baseUrl: string): boolean {
  const host = baseUrl.replace(/^https?:\/\//, "").toLowerCase();
  return host === "localhost" || host === COMPOSE_COLLECTOR_HOST || /^127(\.\d{1,3}){3}$/.test(host);
}

/** `MACHINE_EGRESS` (on, off) and `MACHINE_EGRESS_ENGINE_HOSTS` (a comma list of host patterns, each checked). */
function egressFrom(env: NodeJS.ProcessEnv): Config["egress"] {
  const raw = env.MACHINE_EGRESS?.trim();
  if (raw !== undefined && raw !== "" && raw !== "on" && raw !== "off") throw new Error(`MACHINE_EGRESS must be on or off, got "${raw}"`);
  const engineHosts = (env.MACHINE_EGRESS_ENGINE_HOSTS ?? "").split(",").map(normalizeHostPattern).filter((entry) => entry !== "");
  for (const entry of engineHosts) {
    const problem = hostPatternProblem(entry);
    if (problem) throw new Error(`MACHINE_EGRESS_ENGINE_HOSTS: ${problem}`);
  }
  const relay = env.MACHINE_ENGINE_RELAY?.trim();
  if (relay !== undefined && relay !== "" && relay !== "on" && relay !== "off") throw new Error(`MACHINE_ENGINE_RELAY must be on or off, got "${relay}"`);
  return { enabled: raw !== "off", engineHosts, relay: raw !== "off" && relay !== "off" };
}

/** The sandbox policy file's name in `~/.config/hardness`. */
export const SANDBOX_POLICY_FILE = "sandbox.yaml";

/** The machine sandbox policy: the file `MACHINE_SANDBOX_POLICY` names, else `~/.config/hardness/sandbox.yaml`. Absent: the defaults. Unreadable or invalid: an error naming the file and the key. */
export function sandboxPolicyFrom(env: NodeJS.ProcessEnv, home: string): MachinePolicy {
  const file = env.MACHINE_SANDBOX_POLICY?.trim() || join(home, ".config", "hardness", SANDBOX_POLICY_FILE);
  let text: string;
  try {
    text = readFileSync(file, "utf8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return MachinePolicySchema.parse({});
    throw new Error(`MACHINE_SANDBOX_POLICY ${file} cannot be read: ${(error as Error).message}`);
  }
  let raw: unknown;
  try {
    raw = parseYaml(text) ?? {};
  } catch (error) {
    throw new Error(`MACHINE_SANDBOX_POLICY ${file} is not valid YAML: ${(error as Error).message}`);
  }
  const parsed = MachinePolicySchema.safeParse(raw);
  if (!parsed.success) throw new Error(`MACHINE_SANDBOX_POLICY ${file}: ${machinePolicyProblem(raw)}`);
  if (parsed.data.seccomp !== "default") checkSeccompProfile(parsed.data.seccomp, file);
  return parsed.data;
}

/** The MCP servers file's name in `~/.config/hardness` (RFC 0013). */
export const MCP_SERVERS_FILE = "mcp.yaml";

export const McpFileSchema = z.object({
  servers: z.array(McpServerConfig).default([]),
  /** Whether an untrusted card gets bridged tools at all. */
  untrusted: z.enum(["allow", "deny"]).default("deny"),
});
export type McpFile = z.infer<typeof McpFileSchema>;

/** The machine's MCP servers: the file `MACHINE_MCP_SERVERS` names, else `~/.config/hardness/mcp.yaml`. Absent: none. Unreadable or invalid: an error naming the file and the key. */
export function mcpServersFrom(env: NodeJS.ProcessEnv, home: string): McpFile {
  const file = env.MACHINE_MCP_SERVERS?.trim() || join(home, ".config", "hardness", MCP_SERVERS_FILE);
  let text: string;
  try {
    text = readFileSync(file, "utf8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return McpFileSchema.parse({});
    throw new Error(`MACHINE_MCP_SERVERS ${file} cannot be read: ${(error as Error).message}`);
  }
  let raw: unknown;
  try {
    raw = parseYaml(text) ?? {};
  } catch (error) {
    throw new Error(`MACHINE_MCP_SERVERS ${file} is not valid YAML: ${(error as Error).message}`);
  }
  const parsed = McpFileSchema.safeParse(raw);
  if (!parsed.success) {
    const issue = parsed.error.issues[0]!;
    throw new Error(`MACHINE_MCP_SERVERS ${file}: ${issue.path.join(".")}: ${issue.message}`);
  }
  return parsed.data;
}

/** The policy's seccomp profile must exist, be a readable regular file and parse as JSON: else the machine would start and then fail every stage. Throws, naming the key and the path. */
function checkSeccompProfile(profile: string, policyFile: string): void {
  const where = `MACHINE_SANDBOX_POLICY ${policyFile}: seccomp ${profile}`;
  let text: string;
  try {
    if (!statSync(profile).isFile()) throw Object.assign(new Error("not a regular file"), { code: "NOTFILE" });
    text = readFileSync(profile, "utf8");
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code;
    if (code === "NOTFILE") throw new Error(`${where} is not a regular file`);
    if (code === "ENOENT") throw new Error(`${where} does not exist`);
    throw new Error(`${where} cannot be read: ${(error as Error).message}`);
  }
  try {
    JSON.parse(text);
  } catch (error) {
    throw new Error(`${where} is not valid JSON: ${(error as Error).message}`);
  }
}

export function loadConfig(given: NodeJS.ProcessEnv = process.env): Config {
  // Compose passes a variable you did not set as an empty one: empty is unset, for every variable alike.
  const env: NodeJS.ProcessEnv = Object.fromEntries(Object.entries(given).filter(([, value]) => value !== undefined && value.trim() !== ""));
  const port = env.MACHINE_PORT === undefined ? DEFAULT_PORT : Number(env.MACHINE_PORT);
  if (!Number.isInteger(port) || port < 1 || port > 65_535) {
    throw new Error(`MACHINE_PORT must be a port number, got "${env.MACHINE_PORT}"`);
  }
  const maxConcurrentTasks =
    env.MACHINE_MAX_CONCURRENT === undefined
      ? DEFAULT_MAX_CONCURRENT_TASKS
      : Number(env.MACHINE_MAX_CONCURRENT);
  if (!Number.isInteger(maxConcurrentTasks) || maxConcurrentTasks < 1) {
    throw new Error(`MACHINE_MAX_CONCURRENT must be a positive integer, got "${env.MACHINE_MAX_CONCURRENT}"`);
  }
  const runSlots = env.MACHINE_RUN_SLOTS === undefined || env.MACHINE_RUN_SLOTS === "" ? DEFAULT_RUN_SLOTS : Number(env.MACHINE_RUN_SLOTS);
  if (!Number.isInteger(runSlots) || runSlots < 1 || runSlots > MAX_RUN_SLOTS) throw new Error(`MACHINE_RUN_SLOTS must be a whole number from 1 to ${MAX_RUN_SLOTS}, got "${env.MACHINE_RUN_SLOTS}"`);
  const repos = (env.MACHINE_GITHUB_POLL ?? "")
    .split(",")
    .map((repo) => repo.trim())
    .filter((repo) => repo !== "");
  for (const repo of repos) {
    if (!/^[\w.-]+\/[\w.-]+$/.test(repo)) {
      throw new Error(`MACHINE_GITHUB_POLL must list owner/name repos, got "${repo}"`);
    }
  }
  const managerWikiRepo = env.MACHINE_MANAGER_WIKI_REPO?.trim() || null;
  if (managerWikiRepo !== null && !/^[\w.-]+\/[\w.-]+$/.test(managerWikiRepo)) {
    throw new Error(`MACHINE_MANAGER_WIKI_REPO must be an owner/name repo, got "${managerWikiRepo}"`);
  }
  const statusChannel = env.MACHINE_STATUS_SLACK_CHANNEL?.trim() || null;
  if (statusChannel !== null && !/^[CGD][A-Z0-9]+$/.test(statusChannel)) throw new Error(`MACHINE_STATUS_SLACK_CHANNEL must be a channel id like C0123ABC, got "${statusChannel}"`);
  const statusDay = (env.MACHINE_STATUS_REPORT_DAY?.trim().toLowerCase() || "monday") as StatusDay;
  if (!STATUS_DAYS.includes(statusDay)) throw new Error(`MACHINE_STATUS_REPORT_DAY must be a weekday like monday, got "${env.MACHINE_STATUS_REPORT_DAY}"`);
  const pollSeconds = env.MACHINE_GITHUB_POLL_INTERVAL === undefined ? 300 : Number(env.MACHINE_GITHUB_POLL_INTERVAL);
  if (!Number.isInteger(pollSeconds) || pollSeconds < 1) {
    throw new Error(
      `MACHINE_GITHUB_POLL_INTERVAL must be a positive integer (seconds), got "${env.MACHINE_GITHUB_POLL_INTERVAL}"`,
    );
  }
  const prsSeconds = env.MACHINE_GITHUB_PRS_INTERVAL === undefined ? 60 : Number(env.MACHINE_GITHUB_PRS_INTERVAL);
  if (!Number.isInteger(prsSeconds) || prsSeconds < 1) {
    throw new Error(
      `MACHINE_GITHUB_PRS_INTERVAL must be a positive integer (seconds), got "${env.MACHINE_GITHUB_PRS_INTERVAL}"`,
    );
  }
  const prsAllSeconds = env.MACHINE_GITHUB_PRS_ALL_INTERVAL === undefined ? 900 : Number(env.MACHINE_GITHUB_PRS_ALL_INTERVAL);
  if (!Number.isInteger(prsAllSeconds) || prsAllSeconds < 1) {
    throw new Error(
      `MACHINE_GITHUB_PRS_ALL_INTERVAL must be a positive integer (seconds), got "${env.MACHINE_GITHUB_PRS_ALL_INTERVAL}"`,
    );
  }
  const shipSeconds = env.MACHINE_SHIP_POLL_INTERVAL === undefined ? null : Number(env.MACHINE_SHIP_POLL_INTERVAL);
  if (shipSeconds !== null && (!Number.isInteger(shipSeconds) || shipSeconds < 1)) {
    throw new Error(`MACHINE_SHIP_POLL_INTERVAL must be a positive integer (seconds), got "${env.MACHINE_SHIP_POLL_INTERVAL}"`);
  }
  const retentionDays =
    env.MACHINE_RETENTION_DAYS === undefined ? DEFAULT_RETENTION_DAYS : Number(env.MACHINE_RETENTION_DAYS);
  if (!Number.isInteger(retentionDays) || retentionDays < 0) {
    throw new Error(`MACHINE_RETENTION_DAYS must be a non-negative integer, got "${env.MACHINE_RETENTION_DAYS}"`);
  }
  const decisionRetentionDays = env.MACHINE_DECISIONS_RETENTION_DAYS === undefined || env.MACHINE_DECISIONS_RETENTION_DAYS === "" ? 365 : Number(env.MACHINE_DECISIONS_RETENTION_DAYS);
  if (!Number.isInteger(decisionRetentionDays) || decisionRetentionDays < 0) {
    throw new Error(`MACHINE_DECISIONS_RETENTION_DAYS must be a non-negative integer, got "${env.MACHINE_DECISIONS_RETENTION_DAYS}"`);
  }
  const decisionMaxMb = env.MACHINE_DECISIONS_MAX_MB === undefined || env.MACHINE_DECISIONS_MAX_MB === "" ? 4096 : Number(env.MACHINE_DECISIONS_MAX_MB);
  if (!Number.isInteger(decisionMaxMb) || decisionMaxMb < 0) {
    throw new Error(`MACHINE_DECISIONS_MAX_MB must be a non-negative integer (megabytes), got "${env.MACHINE_DECISIONS_MAX_MB}"`);
  }
  const worktreeRetentionDays =
    env.MACHINE_WORKTREE_RETENTION_DAYS === undefined ? DEFAULT_WORKTREE_RETENTION_DAYS : Number(env.MACHINE_WORKTREE_RETENTION_DAYS);
  if (!Number.isInteger(worktreeRetentionDays) || worktreeRetentionDays < 0) {
    throw new Error(`MACHINE_WORKTREE_RETENTION_DAYS must be a non-negative integer, got "${env.MACHINE_WORKTREE_RETENTION_DAYS}"`);
  }
  const restartPolicy = (env.MACHINE_RESTART_POLICY ?? "requeue") as RestartPolicy;
  if (!RESTART_POLICIES.includes(restartPolicy)) {
    throw new Error(`MACHINE_RESTART_POLICY must be requeue or escalate, got "${env.MACHINE_RESTART_POLICY}"`);
  }
  const maxPerStage: Record<string, number> = {};
  for (const pair of (env.MACHINE_MAX_PER_STAGE ?? "").split(",").map((p) => p.trim()).filter(Boolean)) {
    const match = /^([a-z0-9_]+)=(\d+)$/.exec(pair);
    const stage = match?.[1] as TaskState | undefined;
    const cap = Number(match?.[2]);
    if (!stage || !RUNNING.has(stage) || !Number.isInteger(cap) || cap < 1) {
      throw new Error(`MACHINE_MAX_PER_STAGE must list <running stage>=<positive integer> pairs, got "${pair}"`);
    }
    maxPerStage[stage] = cap;
  }
  const repoMap: Record<string, string> = {};
  for (const pair of (env.MACHINE_REPO_MAP ?? "").split(",").map((p) => p.trim()).filter(Boolean)) {
    const match = /^([\w.-]+\/[\w.-]+)=(\/.+)$/.exec(pair);
    if (!match) throw new Error(`MACHINE_REPO_MAP must list owner/name=/absolute/path pairs, got "${pair}"`);
    repoMap[match[1]!] = match[2]!;
  }
  const slackScope = env.MACHINE_SLACK_SCOPE === undefined || env.MACHINE_SLACK_SCOPE === "" ? "opted_in" : env.MACHINE_SLACK_SCOPE;
  if (slackScope !== "opted_in" && slackScope !== "all") throw new Error(`MACHINE_SLACK_SCOPE must be opted_in or all, got "${slackScope}"`);
  const slackToken = env.MACHINE_SLACK_TOKEN ?? "";
  const slackChannel = env.MACHINE_SLACK_CHANNEL ?? "";
  if ((slackToken === "") !== (slackChannel === "")) {
    throw new Error("MACHINE_SLACK_TOKEN and MACHINE_SLACK_CHANNEL go together; set both or neither");
  }
  const inboxSeconds = env.MACHINE_SLACK_INBOX_INTERVAL === undefined ? 60 : Number(env.MACHINE_SLACK_INBOX_INTERVAL);
  if (!Number.isInteger(inboxSeconds) || inboxSeconds < 1) {
    throw new Error(`MACHINE_SLACK_INBOX_INTERVAL must be a positive integer (seconds), got "${env.MACHINE_SLACK_INBOX_INTERVAL}"`);
  }
  let digestAt: SlackInboxConfig["digestAt"] = null;
  if (env.MACHINE_SLACK_DIGEST_AT !== undefined && env.MACHINE_SLACK_DIGEST_AT !== "") {
    const match = /^(\d{1,2}):(\d{2})$/.exec(env.MACHINE_SLACK_DIGEST_AT);
    const hour = Number(match?.[1]);
    const minute = Number(match?.[2]);
    if (!match || hour > 23 || minute > 59) throw new Error(`MACHINE_SLACK_DIGEST_AT must be HH:MM, got "${env.MACHINE_SLACK_DIGEST_AT}"`);
    digestAt = { hour, minute };
  }
  let jira: JiraConfig | null = null;
  if (env.MACHINE_JIRA !== "off") {
    const site = env.MACHINE_JIRA_SITE?.trim().replace(/\/+$/, "") ?? "";
    const email = env.MACHINE_JIRA_EMAIL?.trim() ?? "";
    const token = env.MACHINE_JIRA_TOKEN?.trim() ?? "";
    const set = [site, email, token].filter((v) => v !== "").length;
    if (set > 0 && set < 3) throw new Error("MACHINE_JIRA_SITE, MACHINE_JIRA_EMAIL and MACHINE_JIRA_TOKEN go together; set all three or none");
    if (set === 3) {
      if (!/^https:\/\/[^/\s]+$/.test(site)) throw new Error(`MACHINE_JIRA_SITE must be the site's https url, like https://acme.atlassian.net, got "${env.MACHINE_JIRA_SITE}"`);
      const expires = env.MACHINE_JIRA_TOKEN_EXPIRES?.trim() || null;
      if (expires !== null && Number.isNaN(Date.parse(expires))) throw new Error(`MACHINE_JIRA_TOKEN_EXPIRES must be an ISO date like 2027-01-31, got "${env.MACHINE_JIRA_TOKEN_EXPIRES}"`);
      jira = { site, email, token, cloudId: env.MACHINE_JIRA_CLOUD_ID?.trim() || null, tokenExpiresAt: expires };
    }
  }
  const ddApiKey = env.MACHINE_DATADOG_API_KEY?.trim() ?? "";
  const ddAppKey = env.MACHINE_DATADOG_APP_KEY?.trim() ?? "";
  if ((ddApiKey === "") !== (ddAppKey === "")) throw new Error("MACHINE_DATADOG_API_KEY and MACHINE_DATADOG_APP_KEY go together; set both or neither");
  const incidentSlackChannel = env.MACHINE_INCIDENT_SLACK_CHANNEL?.trim() || null;
  if (incidentSlackChannel !== null && !/^[CGD][A-Z0-9]+$/.test(incidentSlackChannel)) throw new Error(`MACHINE_INCIDENT_SLACK_CHANNEL must be a channel id like C0123ABC, got "${incidentSlackChannel}"`);
  const incidentJiraProject = env.MACHINE_INCIDENT_JIRA_PROJECT?.trim() || null;
  if (incidentJiraProject !== null && !/^[A-Z][A-Z0-9_]+$/.test(incidentJiraProject)) throw new Error(`MACHINE_INCIDENT_JIRA_PROJECT must be a project key like OPS, got "${incidentJiraProject}"`);
  let sentry: SentryConfig | null = null;
  const sentryToken = env.MACHINE_SENTRY_TOKEN?.trim() ?? "";
  const sentryOrg = env.MACHINE_SENTRY_ORG?.trim() ?? "";
  if ((sentryToken === "") !== (sentryOrg === "")) throw new Error("MACHINE_SENTRY_TOKEN and MACHINE_SENTRY_ORG go together; set both or neither");
  if (sentryToken !== "") {
    if (!/^[\w.-]+$/.test(sentryOrg)) throw new Error(`MACHINE_SENTRY_ORG must be the organization's slug, got "${env.MACHINE_SENTRY_ORG}"`);
    const projects = (env.MACHINE_SENTRY_PROJECTS ?? "").split(",").map((p) => p.trim()).filter((p) => p !== "");
    for (const project of projects) if (!/^[\w.-]+$/.test(project)) throw new Error(`MACHINE_SENTRY_PROJECTS must list project slugs, got "${project}"`);
    const url = (env.MACHINE_SENTRY_URL?.trim() || "https://sentry.io").replace(/\/+$/, "");
    if (!/^https:\/\/[^/\s]+$/.test(url)) throw new Error(`MACHINE_SENTRY_URL must be an https address like https://sentry.io, got "${env.MACHINE_SENTRY_URL}"`);
    sentry = { token: sentryToken, org: sentryOrg, projects, url };
  }
  const sla = {
    gateSecs: env.MACHINE_SLA_GATE === undefined || env.MACHINE_SLA_GATE === "" ? DEFAULT_GATE_SECS : parseDuration(env.MACHINE_SLA_GATE, "MACHINE_SLA_GATE"),
    cycleSecs: env.MACHINE_SLA_CYCLE === undefined || env.MACHINE_SLA_CYCLE === "" ? null : parseDuration(env.MACHINE_SLA_CYCLE, "MACHINE_SLA_CYCLE"),
  };
  const home = env.HOME ?? homedir();
  const stateDir = stateDirFrom(env, home);
  const rules = env.MACHINE_SLACK_RULES?.trim();
  const host = env.MACHINE_HOST ?? "127.0.0.1";
  const apiToken = env.MACHINE_API_TOKEN?.replace(/\s+/g, "") || secretFileSync(join(home, ".config", "hardness", API_TOKEN_FILE));
  if (!isLoopback(host) && apiToken === null) {
    throw new Error(
      `MACHINE_HOST=${host} reaches beyond this computer, so the API needs a token: set MACHINE_API_TOKEN or put one in ~/.config/hardness/${API_TOKEN_FILE} (e.g. openssl rand -hex 32)`,
    );
  }
  return {
    databaseUrl: env.DATABASE_URL ?? DEFAULT_DATABASE_URL,
    port,
    host,
    publicPort: env.MACHINE_PUBLIC_PORT === undefined || env.MACHINE_PUBLIC_PORT === "" ? null : portFrom(env, "MACHINE_PUBLIC_PORT", port),
    apiToken,
    agents: env.MACHINE_AGENTS !== "off",
    egress: egressFrom(env),
    maxConcurrentTasks,
    runSlots,
    runnerImage: env.RUNNER_IMAGE ?? "hardness-runner:dev",
    runnerQaImage: env.RUNNER_QA_IMAGE ?? "hardness-runner-qa:dev",
    runnerVideoImage: env.RUNNER_VIDEO_IMAGE ?? "hardness-runner-video:dev",
    runnerGuardImage: env.RUNNER_GUARD_IMAGE ?? "hardness-runner-guard:dev",
    guardJudgePort: portFrom(env, "MACHINE_GUARD_JUDGE_PORT", DEFAULT_GUARD_JUDGE_PORT),
    worktreesDir: env.WORKTREES_DIR ?? join(home, "Developer", "worktrees"),
    stateDir,
    credentialsDir: credentialsDirFrom(env, stateDir),
    version: versionFrom(env),
    githubPoll: { repos, intervalMs: pollSeconds * 1000, label: env.MACHINE_GITHUB_LABEL ?? "ready-for-agent" },
    githubPrs: { enabled: env.MACHINE_GITHUB_PRS !== "off", intervalMs: prsSeconds * 1000, allIntervalMs: prsAllSeconds * 1000 },
    shipPoll: { intervalMs: shipSeconds === null ? null : shipSeconds * 1000 },
    graphIntervalSecs: graphIntervalSecs(env),
    githubToken: env.GITHUB_TOKEN?.trim() || env.GH_TOKEN?.trim() || null,
    repoMap,
    reposDir: env.MACHINE_REPOS_DIR ?? join(home, "Developer"),
    threadReplies: env.MACHINE_THREAD_REPLIES !== "off",
    publicUrl: publicUrlOf(env.MACHINE_PUBLIC_URL),
    groundTruth: env.MACHINE_GROUND_TRUTH !== "off",
    economy: env.MACHINE_ECONOMY !== "off",
    complianceEvidence: env.MACHINE_COMPLIANCE_EVIDENCE !== "off" && env.MACHINE_COMPLIANCE_EVIDENCE !== "0",
    accessReview: env.MACHINE_ACCESS_REVIEW !== "off" && env.MACHINE_ACCESS_REVIEW !== "0",
    vulnTriage: env.MACHINE_VULN_TRIAGE !== "off" && env.MACHINE_VULN_TRIAGE !== "0",
    managerWikiRepo,
    statusReport: { enabled: managerWikiRepo !== null && env.MACHINE_STATUS_REPORT !== "off" && env.MACHINE_STATUS_REPORT !== "0", slackChannel: statusChannel, day: statusDay },
    incidents: { enabled: env.MACHINE_INCIDENTS !== "off" && env.MACHINE_INCIDENTS !== "0", slackChannel: incidentSlackChannel, jiraJql: env.MACHINE_INCIDENT_JIRA_JQL?.trim() || "issuetype = Incident AND updated >= -1d", jiraProject: incidentJiraProject },
    decisions: { enabled: env.MACHINE_DECISIONS !== "off", retentionDays: decisionRetentionDays, maxMb: decisionMaxMb },
    slack: slackToken === "" ? null : { token: slackToken, channel: slackChannel },
    slackInbox: {
      enabled: env.MACHINE_SLACK_INBOX !== "off",
      userToken: env.MACHINE_SLACK_USER_TOKEN?.trim() || null,
      appToken: env.MACHINE_SLACK_APP_TOKEN?.trim() || null,
      intervalMs: inboxSeconds * 1000,
      markRead: env.MACHINE_SLACK_MARK_READ === "on",
      rulesPath: rules ? (isAbsolute(rules) ? rules : resolve(repoRoot(), rules)) : join(stateDir, "slack-triage.md"),
      digestAt,
      scope: slackScope,
    },
    jira,
    jiraEnabled: env.MACHINE_JIRA !== "off",
    sentry,
    datadog: { apiKey: ddApiKey, appKey: ddAppKey, site: normaliseSite(env.MACHINE_DATADOG_SITE ?? "datadoghq.com") || "datadoghq.com", scope: (env.MACHINE_DATADOG_SCOPE ?? "").trim() },
    sla,
    retentionDays,
    worktreeRetentionDays,
    maxPerRepo: optionalPositiveInt(env, "MACHINE_MAX_PER_REPO"),
    maxPerStage,
    taskBudgetUsd: optionalUsd(env, "MACHINE_TASK_BUDGET_USD"),
    dailyBudgetUsd: optionalUsd(env, "MACHINE_DAILY_BUDGET_USD"),
    disabledRuntimes: disabledRuntimes(env),
    engineBudgets: engineBudgets(env),
    restartPolicy,
    traces: tracesConfig(env, home),
    sandboxPolicy: sandboxPolicyFrom(env, home),
    mcp: mcpServersFrom(env, home),
  };
}

/** `MACHINE_CREDENTIALS_DIR`, an absolute path; else `credentials` in the state dir. */
export function credentialsDirFrom(env: NodeJS.ProcessEnv, stateDir: string): string {
  const dir = env.MACHINE_CREDENTIALS_DIR?.trim();
  if (!dir) return join(stateDir, "credentials");
  if (!isAbsolute(dir)) throw new Error(`MACHINE_CREDENTIALS_DIR must be an absolute path, got "${dir}"`);
  return dir;
}

function versionFrom(env: NodeJS.ProcessEnv): string {
  const version = env.LUNA_VERSION?.trim() ?? "";
  return /^[\w.+-]{1,64}$/.test(version) ? version : "dev";
}

/** An http(s) URL with no whitespace, angle bracket or quote, without its trailing slash; null for anything else. */
function publicUrlOf(value: string | undefined): string | null {
  if (!value || !/^https?:\/\/[^\s<>"']+$/i.test(value)) return null;
  return value.replace(/\/+$/, "");
}
