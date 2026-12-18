// settings/machine (RFC 0015, B9): the machine-wide values, copied once from the environment, then the database's; applied with no restart.
import { describe, expect, it } from "vitest";

import { testSettings } from "@hardness/testing/settings";
import { type MachineSettingsConfig, applyMachineValues, exactOf, fixedSettings, machineValues, machineValuesOf, seedMachineValues, settleMachineValues, storedMachineValues } from "../machine-settings.ts";

/** What `loadConfig` gives for the environment the tests below describe: the machine's values, in the units it holds them (ms, secs). */
const configOf = (over: Partial<MachineSettingsConfig> = {}): MachineSettingsConfig => ({
  port: 4317,
  host: "127.0.0.1",
  publicPort: null,
  agents: true,
  egress: { enabled: true, relay: true },
  maxConcurrentTasks: 3,
  runSlots: 1,
  maxPerRepo: 2,
  maxPerStage: {},
  runnerImage: "hardness-runner:dev",
  runnerQaImage: "hardness-runner-qa:dev",
  runnerVideoImage: "hardness-runner-video:dev",
  githubPoll: { repos: ["acme/app"], intervalMs: 600_000, label: "agent" },
  githubPrs: { intervalMs: 90_000 },
  shipPoll: { intervalMs: 120_000 },
  graphIntervalSecs: 1200,
  sla: { gateSecs: 14_400, cycleSecs: 259_200 },
  retentionDays: 30,
  worktreeRetentionDays: 7,
  taskBudgetUsd: 5,
  dailyBudgetUsd: 40,
  disabledRuntimes: [],
  engineBudgets: { codex: 0, openai: 20 },
  restartPolicy: "requeue",
  traces: { mode: "off" },
  ...over,
});
// No variable set: the defaults, with the graph poll off.
const bareConfig = (): MachineSettingsConfig =>
  configOf({ maxConcurrentTasks: 4, maxPerRepo: null, githubPoll: { repos: [], intervalMs: 300_000, label: "ready-for-agent" }, githubPrs: { intervalMs: 60_000 }, shipPoll: { intervalMs: null }, graphIntervalSecs: null, sla: { gateSecs: 172_800, cycleSecs: null }, retentionDays: 90, worktreeRetentionDays: 1, taskBudgetUsd: null, dailyBudgetUsd: null, engineBudgets: {} });

describe("settings/machine", () => {
  it("reads the environment's values in the area's shape", () => {
    expect(machineValuesOf(configOf())).toEqual({
      maxConcurrent: 3, maxPerRepo: 2, maxPerStage: null, taskBudgetUsd: 5, dayBudgetUsd: 40, engineBudgets: { codex: 0, openai: 20 },
      intervals: { githubPrsSeconds: 90, shipPollMinutes: 2, graphMinutes: 20 },
      issueIntake: { repos: ["acme/app"], label: "agent", everySeconds: 600 },
      retention: { runsDays: 30, worktreesDays: 7 },
      sla: { gate: "4h", cycle: "3d" },
    });
    expect(machineValuesOf(bareConfig())).toMatchObject({ maxPerRepo: null, taskBudgetUsd: null, intervals: { graphMinutes: null, shipPollMinutes: null }, sla: { gate: "2d", cycle: "off" } });
  });

  it("copies the environment's values once, as the first values; after that the database wins", async () => {
    const settings = await testSettings();
    settings.define("machine", machineValues);
    const port = settings.port("machine");
    const first = configOf();
    expect(await seedMachineValues(port, first)).toBe(true);
    expect((await port.read()).values).toMatchObject({ maxConcurrent: 3 });
    const rev = settings.get("machine").rev;
    await settings.patch("machine", rev, { values: { maxConcurrent: 6 } });
    expect(await seedMachineValues(port, configOf({ maxConcurrentTasks: 9 }))).toBe(false);
    expect(settings.get("machine").values).toMatchObject({ maxConcurrent: 6, maxPerRepo: 2 });
  });

  it("takes a patch member by member and refuses a value that does not fit", async () => {
    const settings = await testSettings();
    settings.define("machine", machineValues);
    await seedMachineValues(settings.port("machine"), configOf());
    const after = await settings.patch("machine", settings.get("machine").rev, { values: { intervals: { graphMinutes: 5 }, sla: { cycle: "off" }, engineBudgets: { jev: 3 } } });
    expect(after.values).toMatchObject({ intervals: { githubPrsSeconds: 90, shipPollMinutes: 2, graphMinutes: 5 }, sla: { gate: "4h", cycle: "off" }, engineBudgets: { jev: 3 } });
    // Null on a value that may be null is that null (no cap, off), not a member taken away.
    expect((await settings.patch("machine", after.rev, { values: { maxPerRepo: null, intervals: { graphMinutes: null } } })).values).toMatchObject({ maxPerRepo: null, intervals: { githubPrsSeconds: 90, graphMinutes: null } });
    for (const bad of [{ maxConcurrent: 0 }, { sla: { gate: "soon" } }, { engineBudgets: { claude: 5 } }, { nope: 1 }, { maxPerStage: 2 }]) await expect(settings.patch("machine", settings.get("machine").rev, { values: bad })).rejects.toThrow();
  });

  it("lays the values over the machine's config, so what reads it at each use sees them", () => {
    const config = configOf();
    const budgets = config.engineBudgets;
    applyMachineValues(config, {}, { ...machineValuesOf(config), maxConcurrent: 8, maxPerRepo: null, taskBudgetUsd: null, dayBudgetUsd: 12, engineBudgets: { openai: 1 }, intervals: { githubPrsSeconds: 30, shipPollMinutes: null, graphMinutes: null }, issueIntake: { repos: [], label: "x", everySeconds: 60 }, retention: { runsDays: 0, worktreesDays: 1 }, sla: { gate: "off", cycle: "2d" } });
    expect(config).toMatchObject({ maxConcurrentTasks: 8, maxPerRepo: null, taskBudgetUsd: null, dailyBudgetUsd: 12, githubPrs: { intervalMs: 30_000 }, shipPoll: { intervalMs: null }, graphIntervalSecs: null, githubPoll: { repos: [], label: "x", intervalMs: 60_000 }, retentionDays: 0, worktreeRetentionDays: 1, sla: { gateSecs: null, cycleSecs: 172_800 } });
    // The engine budgets keep their object: the gates hold it.
    expect(config.engineBudgets).toBe(budgets);
    expect(budgets).toEqual({ openai: 1 });
  });

  it("names the structural settings read-only, each a restart away, and no secret's value", () => {
    const fixed = fixedSettings(configOf());
    expect(fixed.every((entry) => entry.restart === true)).toBe(true);
    expect(fixed.find((entry) => entry.name === "DATABASE_URL")).toEqual({ name: "DATABASE_URL", value: null, restart: true });
    expect(fixed.find((entry) => entry.name === "MACHINE_API_TOKEN")?.value).toBeNull();
    expect(fixed.find((entry) => entry.name === "MACHINE_PORT")?.value).toBe("4317");
    expect(JSON.stringify(fixed)).not.toMatch(/pw@|t0k3n/);
  });

  it("keeps an environment value that is not a whole number of minutes exact until a person changes that field", async () => {
    const odd = () => configOf({ shipPoll: { intervalMs: 90_000 }, graphIntervalSecs: 100, sla: { gateSecs: 90, cycleSecs: 259_200 } });
    const first = odd();
    expect(exactOf(first)).toEqual({ shipPollMs: 90_000, graphSecs: 100, slaGateSecs: 90 });
    const settings = await testSettings();
    settings.define("machine", machineValues);
    await seedMachineValues(settings.port("machine"), first);
    // The wire shows minutes and no trace of the exact values; the effective values are the environment's own.
    const shown = settings.get("machine").values;
    expect(shown).toMatchObject({ intervals: { shipPollMinutes: 2, graphMinutes: 2 }, sla: { gate: "2m", cycle: "3d" } });
    expect(shown).not.toHaveProperty("_exact");
    const effective = odd();
    const stored = storedMachineValues((await settings.port("machine").raw!()))!;
    applyMachineValues(effective, stored.exact, stored.values);
    expect(effective).toMatchObject({ shipPoll: { intervalMs: 90_000 }, graphIntervalSecs: 100, sla: { gateSecs: 90, cycleSecs: 259_200 } });
    // Another field changes nothing of it; the field itself, named, takes the person's value and drops its exact one.
    await settings.patch("machine", settings.get("machine").rev, { values: { maxConcurrent: 7 } });
    expect(storedMachineValues(await settings.port("machine").raw!())!.exact).toEqual({ shipPollMs: 90_000, graphSecs: 100, slaGateSecs: 90 });
    await settings.patch("machine", settings.get("machine").rev, { values: { intervals: { shipPollMinutes: 2 } } });
    const after = storedMachineValues(await settings.port("machine").raw!())!;
    expect(after.exact).toEqual({ graphSecs: 100, slaGateSecs: 90 });
    applyMachineValues(effective, after.exact, after.values);
    expect(effective.shipPoll.intervalMs).toBe(120_000);
    expect(effective.graphIntervalSecs).toBe(100);
    // A client cannot name it.
    await expect(settings.patch("machine", settings.get("machine").rev, { values: { _exact: { shipPollMs: 1 } } })).rejects.toThrow();
  });

  it("holds the intervals a person sets to a floor, as issues, and takes the environment's own below it", async () => {
    const settings = await testSettings();
    settings.define("machine", machineValues);
    await seedMachineValues(settings.port("machine"), configOf({ githubPrs: { intervalMs: 5000 } }));
    expect(settings.get("machine").values).toMatchObject({ intervals: { githubPrsSeconds: 5 } });
    for (const bad of [{ intervals: { githubPrsSeconds: 29 } }, { issueIntake: { everySeconds: 10 } }, { intervals: { graphMinutes: 0 } }]) {
      const error = await settings.patch("machine", settings.get("machine").rev, { values: bad }).catch((e: unknown) => e);
      expect(error, JSON.stringify(bad)).toBeInstanceOf(Error);
    }
    await settings.patch("machine", settings.get("machine").rev, { values: { maxConcurrent: 2 } });
    expect((await settings.patch("machine", settings.get("machine").rev, { values: { intervals: { githubPrsSeconds: 30 }, issueIntake: { everySeconds: 30 } } })).values).toMatchObject({ intervals: { githubPrsSeconds: 30 } });
  });

  it("falls back to the environment's values when the stored ones do not read, and says so", () => {
    const config = configOf();
    expect(settleMachineValues(config, { maxConcurrent: 0 })).toMatch(/maxConcurrent/);
    expect(config.maxConcurrentTasks).toBe(3);
    const good = { ...machineValuesOf(config), maxConcurrent: 9 };
    expect(settleMachineValues(config, good)).toBeNull();
    expect(config.maxConcurrentTasks).toBe(9);
  });
});
