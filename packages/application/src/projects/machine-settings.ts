// `settings/machine` (RFC 0015, B9): the machine-wide values. The environment's are copied once as the first values (`seedMachineValues`); after that the
// database wins. `applyMachineValues` lays them over the machine's config, so what reads the config at each use sees them at once, and the parts that took
// a value when they were built are told by their own listener of the area (the pipeline's slots and ceilings, the clocks, the pollers and the graph watch).
import { type EngineBudgets, type FixedSetting, MachineValues, type RuntimeId } from "@hardness/contracts";
import { z } from "zod";

import type { RestartPolicy } from "@application/pipeline/pipeline.ts";
import { mergePatch } from "@hardness/domain/projects";
import { parseDuration } from "@hardness/domain/inbox";
import type { AreaValues, SettingsPort } from "./settings.ts";

/** The slice of the machine's config this area reads and lays stored values over: `apps/machine/src/config.ts`'s `Config` has all of it. */
export interface MachineSettingsConfig {
  port: number;
  host: string;
  publicPort: number | null;
  agents: boolean;
  egress: { enabled: boolean; relay: boolean };
  maxConcurrentTasks: number;
  runSlots: number;
  maxPerRepo: number | null;
  maxPerStage: Record<string, number>;
  runnerImage: string;
  runnerQaImage: string;
  runnerVideoImage: string;
  githubPoll: { repos: string[]; intervalMs: number; label: string };
  githubPrs: { intervalMs: number };
  shipPoll: { intervalMs: number | null };
  graphIntervalSecs: number | null;
  sla: { gateSecs: number | null; cycleSecs: number | null };
  retentionDays: number;
  worktreeRetentionDays: number;
  taskBudgetUsd: number | null;
  dailyBudgetUsd: number | null;
  disabledRuntimes: RuntimeId[];
  engineBudgets: EngineBudgets;
  restartPolicy: RestartPolicy;
  traces: { mode: string };
}

const MINUTE = 60;
const UNITS: Array<[string, number]> = [["d", 86_400], ["h", 3_600], ["m", MINUTE]];

/** Seconds as a clock: the largest unit that says them whole, in minutes at least (rounded up); null is `off`. */
export const clockOf = (secs: number | null): string => {
  if (secs === null) return "off";
  for (const [unit, size] of UNITS) if (secs % size === 0) return `${secs / size}${unit}`;
  return `${Math.ceil(secs / MINUTE)}m`;
};

/** Minutes from milliseconds, one at least. */
const minutesOf = (ms: number): number => Math.max(1, Math.round(ms / 60_000));

/** What the environment gave that a whole number of minutes cannot say, kept exact beside the values (never on the wire) until a person changes that field. */
export interface Exact {
  shipPollMs?: number;
  graphSecs?: number;
  slaGateSecs?: number;
  slaCycleSecs?: number;
}

const EXACT_KEY = "_exact";

/** The environment's values that are not a whole number of minutes. */
export function exactOf(config: MachineSettingsConfig): Exact {
  const exact: Exact = {};
  if (config.shipPoll.intervalMs !== null && config.shipPoll.intervalMs % 60_000 !== 0) exact.shipPollMs = config.shipPoll.intervalMs;
  if (config.graphIntervalSecs !== null && config.graphIntervalSecs % MINUTE !== 0) exact.graphSecs = config.graphIntervalSecs;
  if (config.sla.gateSecs !== null && config.sla.gateSecs % MINUTE !== 0) exact.slaGateSecs = config.sla.gateSecs;
  if (config.sla.cycleSecs !== null && config.sla.cycleSecs % MINUTE !== 0) exact.slaCycleSecs = config.sla.cycleSecs;
  return exact;
}

/** The config's machine-wide values in the area's shape. */
export function machineValuesOf(config: MachineSettingsConfig): MachineValues {
  return {
    maxConcurrent: config.maxConcurrentTasks,
    maxPerRepo: config.maxPerRepo,
    maxPerStage: null,
    taskBudgetUsd: config.taskBudgetUsd,
    dayBudgetUsd: config.dailyBudgetUsd,
    engineBudgets: { ...config.engineBudgets },
    intervals: {
      githubPrsSeconds: Math.round(config.githubPrs.intervalMs / 1000),
      shipPollMinutes: config.shipPoll.intervalMs === null ? null : minutesOf(config.shipPoll.intervalMs),
      graphMinutes: config.graphIntervalSecs === null ? null : minutesOf(config.graphIntervalSecs * 1000),
    },
    issueIntake: { repos: [...config.githubPoll.repos], label: config.githubPoll.label, everySeconds: Math.round(config.githubPoll.intervalMs / 1000) },
    retention: { runsDays: config.retentionDays, worktreesDays: config.worktreeRetentionDays },
    sla: { gate: clockOf(config.sla.gateSecs), cycle: clockOf(config.sla.cycleSecs) },
  };
}

/** The values over the config, in place: the engine budgets keep their object, which the gates hold. An exact value stands for its field. */
export function applyMachineValues(config: MachineSettingsConfig, exact: Exact, values: MachineValues): void {
  config.maxConcurrentTasks = values.maxConcurrent;
  config.maxPerRepo = values.maxPerRepo;
  config.taskBudgetUsd = values.taskBudgetUsd;
  config.dailyBudgetUsd = values.dayBudgetUsd;
  for (const key of Object.keys(config.engineBudgets)) delete config.engineBudgets[key];
  Object.assign(config.engineBudgets, values.engineBudgets);
  config.githubPrs.intervalMs = values.intervals.githubPrsSeconds * 1000;
  config.shipPoll.intervalMs = values.intervals.shipPollMinutes === null ? null : (exact.shipPollMs ?? values.intervals.shipPollMinutes * 60_000);
  config.graphIntervalSecs = values.intervals.graphMinutes === null ? null : (exact.graphSecs ?? values.intervals.graphMinutes * MINUTE);
  config.githubPoll.repos = [...values.issueIntake.repos];
  config.githubPoll.label = values.issueIntake.label;
  config.githubPoll.intervalMs = values.issueIntake.everySeconds * 1000;
  config.retentionDays = values.retention.runsDays;
  config.worktreeRetentionDays = values.retention.worktreesDays;
  config.sla.gateSecs = exact.slaGateSecs ?? parseDuration(values.sla.gate, "sla.gate");
  config.sla.cycleSecs = exact.slaCycleSecs ?? parseDuration(values.sla.cycle, "sla.cycle");
}

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);

/** A merge patch's null takes a member away; for a value that may be null (no cap, no ceiling, off) that is the null itself. */
function nullsBack(merged: unknown): unknown {
  if (!isObject(merged)) return merged;
  const out: Record<string, unknown> = { ...merged };
  for (const key of ["maxPerRepo", "maxPerStage", "taskBudgetUsd", "dayBudgetUsd"]) if (!(key in out)) out[key] = null;
  if (isObject(out.intervals)) out.intervals = { shipPollMinutes: null, graphMinutes: null, ...out.intervals };
  return out;
}

/** The floors for what a person sets (the environment's own values may be below them): a poll faster than this only spends the rate limit. */
const FLOORS: Array<[string[], number]> = [
  [["intervals", "githubPrsSeconds"], 30],
  [["issueIntake", "everySeconds"], 30],
];

const at = (value: unknown, path: string[]): unknown => path.reduce<unknown>((on, key) => (isObject(on) ? on[key] : undefined), value);

/** Which exact value each field of the values stands for, and the field a PATCH names to drop it. */
const EXACT_FIELDS: Array<[keyof Exact, string[]]> = [
  ["shipPollMs", ["intervals", "shipPollMinutes"]],
  ["graphSecs", ["intervals", "graphMinutes"]],
  ["slaGateSecs", ["sla", "gate"]],
  ["slaCycleSecs", ["sla", "cycle"]],
];

const ExactSchema = z.object({ shipPollMs: z.number().int().positive(), graphSecs: z.number().int().positive(), slaGateSecs: z.number().int().positive(), slaCycleSecs: z.number().int().positive() }).partial();

/** The stored values split into what the wire shows and what is kept exact beside it. */
function split(stored: Record<string, unknown>): { shown: Record<string, unknown>; exact: Exact } {
  const { [EXACT_KEY]: kept, ...shown } = stored;
  return { shown, exact: ExactSchema.safeParse(kept).data ?? {} };
}

/** The area's values: a JSON merge patch over what is stored (null on a value that may be null sets it to null), the whole held to the schema, and the floors to what
 *  the patch names. What the environment gave exactly stays beside the values until the patch names its field. A value an older machine stored that does not read is
 *  answered as stored. */
export const machineValues: AreaValues = {
  patch(current, part) {
    const { shown, exact } = split(current);
    const parsed = MachineValues.parse(nullsBack(mergePatch(shown, part)));
    const issues: z.core.$ZodIssue[] = [];
    for (const [path, floor] of FLOORS) {
      const named = at(part, path);
      if (typeof named === "number" && named < floor) issues.push({ code: "custom", path, message: `must be at least ${floor}`, input: named });
    }
    if (issues.length > 0) throw new z.ZodRealError(issues);
    const kept: Exact = { ...exact };
    for (const [field, path] of EXACT_FIELDS) if (at(part, path) !== undefined) delete kept[field];
    return { ...parsed, ...(Object.keys(kept).length > 0 ? { [EXACT_KEY]: kept } : {}) } as unknown as Record<string, unknown>;
  },
  read: (stored) => {
    const { shown } = split(stored);
    return (MachineValues.safeParse(shown).data ?? shown) as Record<string, unknown>;
  },
};

/** Copies the environment's values as the first ones, once: true when it did. An area that has values keeps them. */
export async function seedMachineValues(port: SettingsPort, config: MachineSettingsConfig): Promise<boolean> {
  for (let tries = 0; tries < 3; tries++) {
    const area = await port.read();
    if (Object.keys((await port.raw?.()) ?? (area.values as object)).length > 0) return false;
    const exact = exactOf(config);
    const first = { ...machineValuesOf(config), ...(Object.keys(exact).length > 0 ? { [EXACT_KEY]: exact } : {}) };
    if (await port.write(first as unknown as Record<string, unknown>, area.rev)) return true;
  }
  return false;
}

/** The stored values, when they read: what the wire shows and what is kept exact. */
export function storedMachineValues(stored: unknown): { values: MachineValues; exact: Exact } | null {
  if (!isObject(stored)) return null;
  const { shown, exact } = split(stored);
  const values = MachineValues.safeParse(shown);
  return values.success ? { values: values.data, exact } : null;
}

/** Lays the stored values over the config; null when they were, else why they were not (the environment's values stand then, and the area says it). */
export function settleMachineValues(config: MachineSettingsConfig, stored: unknown): string | null {
  const read = storedMachineValues(stored);
  if (read) {
    applyMachineValues(config, read.exact, read.values);
    return null;
  }
  const { shown } = split(isObject(stored) ? stored : {});
  const issue = MachineValues.safeParse(shown).error?.issues[0];
  return `the stored machine-wide values do not read (${issue ? `${issue.path.join(".") || "values"}: ${issue.message}` : "not an object"}); the environment's values stand until they are saved again from Luna`;
}

/** The structural settings, read once at boot: changed in the environment and a restart. A secret's value is never here, nor a host path. */
export function fixedSettings(config: MachineSettingsConfig): FixedSetting[] {
  const fixed = (name: string, value: string | null): FixedSetting => ({ name, value, restart: true });
  return [
    fixed("MACHINE_PORT", String(config.port)),
    fixed("MACHINE_HOST", config.host),
    fixed("MACHINE_PUBLIC_PORT", config.publicPort === null ? null : String(config.publicPort)),
    fixed("DATABASE_URL", null),
    fixed("MACHINE_API_TOKEN", null),
    fixed("MACHINE_AGENTS", config.agents ? "on" : "off"),
    fixed("RUNNER_IMAGE", config.runnerImage),
    fixed("RUNNER_QA_IMAGE", config.runnerQaImage),
    fixed("RUNNER_VIDEO_IMAGE", config.runnerVideoImage),
    fixed("MACHINE_EGRESS", config.egress.enabled ? "on" : "off"),
    fixed("MACHINE_ENGINE_RELAY", config.egress.relay ? "on" : "off"),
    fixed("MACHINE_SANDBOX_POLICY", null),
    fixed("MACHINE_DISABLE_RUNTIMES", config.disabledRuntimes.join(",")),
    fixed("MACHINE_RUN_SLOTS", String(config.runSlots)),
    fixed("MACHINE_MAX_PER_STAGE", Object.entries(config.maxPerStage).map(([stage, n]) => `${stage}=${n}`).join(",")),
    fixed("MACHINE_RESTART_POLICY", config.restartPolicy),
    fixed("MACHINE_TRACES", config.traces.mode),
  ];
}
