// `settings/machine` (RFC 0015, B9): the machine-wide values. The environment's are copied once as the first values (`seedMachineValues`); after that the
// database wins. `applyMachineValues` lays them over the machine's config, so what reads the config at each use sees them at once, and the parts that took
// a value when they were built are told by their own listener of the area (the pipeline's slots and ceilings, the clocks, the pollers and the graph watch).
import { type FixedSetting, MachineValues } from "@hardness/contracts";

import type { Config } from "../config.ts";
import { mergePatch } from "../domain/json-merge-patch.ts";
import { parseDuration } from "../domain/sla.ts";
import type { AreaValues, SettingsPort } from "./settings.ts";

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

/** The config's machine-wide values in the area's shape. */
export function machineValuesOf(config: Config): MachineValues {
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

/** The values over the config, in place: the engine budgets keep their object, which the gates hold. */
export function applyMachineValues(config: Config, values: MachineValues): void {
  config.maxConcurrentTasks = values.maxConcurrent;
  config.maxPerRepo = values.maxPerRepo;
  config.taskBudgetUsd = values.taskBudgetUsd;
  config.dailyBudgetUsd = values.dayBudgetUsd;
  for (const key of Object.keys(config.engineBudgets)) delete config.engineBudgets[key];
  Object.assign(config.engineBudgets, values.engineBudgets);
  config.githubPrs.intervalMs = values.intervals.githubPrsSeconds * 1000;
  config.shipPoll.intervalMs = values.intervals.shipPollMinutes === null ? null : values.intervals.shipPollMinutes * 60_000;
  config.graphIntervalSecs = values.intervals.graphMinutes === null ? null : values.intervals.graphMinutes * MINUTE;
  config.githubPoll.repos = [...values.issueIntake.repos];
  config.githubPoll.label = values.issueIntake.label;
  config.githubPoll.intervalMs = values.issueIntake.everySeconds * 1000;
  config.retentionDays = values.retention.runsDays;
  config.worktreeRetentionDays = values.retention.worktreesDays;
  config.sla.gateSecs = parseDuration(values.sla.gate, "sla.gate");
  config.sla.cycleSecs = parseDuration(values.sla.cycle, "sla.cycle");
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

/** The area's values: a JSON merge patch over what is stored (null on a value that may be null sets it to null), the whole held to the schema. A value an
 *  older machine stored that does not read is answered as stored. */
export const machineValues: AreaValues = {
  patch: (current, part) => MachineValues.parse(nullsBack(mergePatch(current, part))) as unknown as Record<string, unknown>,
  read: (stored) => (MachineValues.safeParse(stored).data ?? stored) as Record<string, unknown>,
};

/** Copies the environment's values as the first ones, once: true when it did. An area that has values keeps them. */
export async function seedMachineValues(port: SettingsPort, config: Config): Promise<boolean> {
  for (let tries = 0; tries < 3; tries++) {
    const area = await port.read();
    if (Object.keys((await port.raw?.()) ?? (area.values as object)).length > 0) return false;
    if (await port.write(machineValuesOf(config) as unknown as Record<string, unknown>, area.rev)) return true;
  }
  return false;
}

/** The values as stored, when they read. */
export const storedMachineValues = (values: unknown): MachineValues | null => MachineValues.safeParse(values).data ?? null;

/** The structural settings, read once at boot: changed in the environment and a restart. A secret's value is never here, nor a host path. */
export function fixedSettings(config: Config): FixedSetting[] {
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
