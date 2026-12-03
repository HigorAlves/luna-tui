// settings/machine (RFC 0015, B9): the machine-wide values, copied once from the environment, then the database's; applied with no restart.
import { describe, expect, it } from "vitest";

import { loadConfig } from "../../../../../apps/machine/src/config.ts";
import { testSettings } from "@hardness/testing/settings";
import { applyMachineValues, exactOf, fixedSettings, machineValues, machineValuesOf, seedMachineValues, settleMachineValues, storedMachineValues } from "../machine-settings.ts";

const env = { HOME: "/h", MACHINE_MAX_CONCURRENT: "3", MACHINE_MAX_PER_REPO: "2", MACHINE_TASK_BUDGET_USD: "5", MACHINE_DAILY_BUDGET_USD: "40", MACHINE_ENGINE_BUDGETS: "codex=0,openai=20", MACHINE_GITHUB_PRS_INTERVAL: "90", MACHINE_SHIP_POLL_INTERVAL: "120", MACHINE_GRAPH_INTERVAL: "1200", MACHINE_GITHUB_POLL: "acme/app", MACHINE_GITHUB_LABEL: "agent", MACHINE_GITHUB_POLL_INTERVAL: "600", MACHINE_RETENTION_DAYS: "30", MACHINE_WORKTREE_RETENTION_DAYS: "7", MACHINE_SLA_GATE: "4h", MACHINE_SLA_CYCLE: "3d", DATABASE_URL: "postgres://u:pw@db/x", MACHINE_API_TOKEN: "t0k3n-value-xyz" };

describe("settings/machine", () => {
  it("reads the environment's values in the area's shape", () => {
    expect(machineValuesOf(loadConfig(env))).toEqual({
      maxConcurrent: 3, maxPerRepo: 2, maxPerStage: null, taskBudgetUsd: 5, dayBudgetUsd: 40, engineBudgets: { codex: 0, openai: 20 },
      intervals: { githubPrsSeconds: 90, shipPollMinutes: 2, graphMinutes: 20 },
      issueIntake: { repos: ["acme/app"], label: "agent", everySeconds: 600 },
      retention: { runsDays: 30, worktreesDays: 7 },
      sla: { gate: "4h", cycle: "3d" },
    });
    expect(machineValuesOf(loadConfig({ HOME: "/h", MACHINE_GRAPH_INTERVAL: "off" }))).toMatchObject({ maxPerRepo: null, taskBudgetUsd: null, intervals: { graphMinutes: null, shipPollMinutes: null }, sla: { gate: "2d", cycle: "off" } });
  });

  it("copies the environment's values once, as the first values; after that the database wins", async () => {
    const settings = await testSettings();
    settings.define("machine", machineValues);
    const port = settings.port("machine");
    const first = loadConfig(env);
    expect(await seedMachineValues(port, first)).toBe(true);
    expect((await port.read()).values).toMatchObject({ maxConcurrent: 3 });
    const rev = settings.get("machine").rev;
    await settings.patch("machine", rev, { values: { maxConcurrent: 6 } });
    expect(await seedMachineValues(port, loadConfig({ ...env, MACHINE_MAX_CONCURRENT: "9" }))).toBe(false);
    expect(settings.get("machine").values).toMatchObject({ maxConcurrent: 6, maxPerRepo: 2 });
  });

  it("takes a patch member by member and refuses a value that does not fit", async () => {
    const settings = await testSettings();
    settings.define("machine", machineValues);
    await seedMachineValues(settings.port("machine"), loadConfig(env));
    const after = await settings.patch("machine", settings.get("machine").rev, { values: { intervals: { graphMinutes: 5 }, sla: { cycle: "off" }, engineBudgets: { jev: 3 } } });
    expect(after.values).toMatchObject({ intervals: { githubPrsSeconds: 90, shipPollMinutes: 2, graphMinutes: 5 }, sla: { gate: "4h", cycle: "off" }, engineBudgets: { jev: 3 } });
    // Null on a value that may be null is that null (no cap, off), not a member taken away.
    expect((await settings.patch("machine", after.rev, { values: { maxPerRepo: null, intervals: { graphMinutes: null } } })).values).toMatchObject({ maxPerRepo: null, intervals: { githubPrsSeconds: 90, graphMinutes: null } });
    for (const bad of [{ maxConcurrent: 0 }, { sla: { gate: "soon" } }, { engineBudgets: { claude: 5 } }, { nope: 1 }, { maxPerStage: 2 }]) await expect(settings.patch("machine", settings.get("machine").rev, { values: bad })).rejects.toThrow();
  });

  it("lays the values over the machine's config, so what reads it at each use sees them", () => {
    const config = loadConfig(env);
    const budgets = config.engineBudgets;
    applyMachineValues(config, {}, { ...machineValuesOf(config), maxConcurrent: 8, maxPerRepo: null, taskBudgetUsd: null, dayBudgetUsd: 12, engineBudgets: { openai: 1 }, intervals: { githubPrsSeconds: 30, shipPollMinutes: null, graphMinutes: null }, issueIntake: { repos: [], label: "x", everySeconds: 60 }, retention: { runsDays: 0, worktreesDays: 1 }, sla: { gate: "off", cycle: "2d" } });
    expect(config).toMatchObject({ maxConcurrentTasks: 8, maxPerRepo: null, taskBudgetUsd: null, dailyBudgetUsd: 12, githubPrs: { intervalMs: 30_000 }, shipPoll: { intervalMs: null }, graphIntervalSecs: null, githubPoll: { repos: [], label: "x", intervalMs: 60_000 }, retentionDays: 0, worktreeRetentionDays: 1, sla: { gateSecs: null, cycleSecs: 172_800 } });
    // The engine budgets keep their object: the gates hold it.
    expect(config.engineBudgets).toBe(budgets);
    expect(budgets).toEqual({ openai: 1 });
  });

  it("names the structural settings read-only, each a restart away, and no secret's value", () => {
    const fixed = fixedSettings(loadConfig(env));
    expect(fixed.every((entry) => entry.restart === true)).toBe(true);
    expect(fixed.find((entry) => entry.name === "DATABASE_URL")).toEqual({ name: "DATABASE_URL", value: null, restart: true });
    expect(fixed.find((entry) => entry.name === "MACHINE_API_TOKEN")?.value).toBeNull();
    expect(fixed.find((entry) => entry.name === "MACHINE_PORT")?.value).toBe("4317");
    expect(JSON.stringify(fixed)).not.toMatch(/pw@|t0k3n/);
  });

  it("keeps an environment value that is not a whole number of minutes exact until a person changes that field", async () => {
    const odd = { ...env, MACHINE_SHIP_POLL_INTERVAL: "90", MACHINE_GRAPH_INTERVAL: "100", MACHINE_SLA_GATE: "90", MACHINE_SLA_CYCLE: "3d" };
    const first = loadConfig(odd);
    expect(exactOf(first)).toEqual({ shipPollMs: 90_000, graphSecs: 100, slaGateSecs: 90 });
    const settings = await testSettings();
    settings.define("machine", machineValues);
    await seedMachineValues(settings.port("machine"), first);
    // The wire shows minutes and no trace of the exact values; the effective values are the environment's own.
    const shown = settings.get("machine").values;
    expect(shown).toMatchObject({ intervals: { shipPollMinutes: 2, graphMinutes: 2 }, sla: { gate: "2m", cycle: "3d" } });
    expect(shown).not.toHaveProperty("_exact");
    const effective = loadConfig(odd);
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
    await seedMachineValues(settings.port("machine"), loadConfig({ ...env, MACHINE_GITHUB_PRS_INTERVAL: "5" }));
    expect(settings.get("machine").values).toMatchObject({ intervals: { githubPrsSeconds: 5 } });
    for (const bad of [{ intervals: { githubPrsSeconds: 29 } }, { issueIntake: { everySeconds: 10 } }, { intervals: { graphMinutes: 0 } }]) {
      const error = await settings.patch("machine", settings.get("machine").rev, { values: bad }).catch((e: unknown) => e);
      expect(error, JSON.stringify(bad)).toBeInstanceOf(Error);
    }
    await settings.patch("machine", settings.get("machine").rev, { values: { maxConcurrent: 2 } });
    expect((await settings.patch("machine", settings.get("machine").rev, { values: { intervals: { githubPrsSeconds: 30 }, issueIntake: { everySeconds: 30 } } })).values).toMatchObject({ intervals: { githubPrsSeconds: 30 } });
  });

  it("falls back to the environment's values when the stored ones do not read, and says so", () => {
    const config = loadConfig(env);
    expect(settleMachineValues(config, { maxConcurrent: 0 })).toMatch(/maxConcurrent/);
    expect(config.maxConcurrentTasks).toBe(3);
    const good = { ...machineValuesOf(config), maxConcurrent: 9 };
    expect(settleMachineValues(config, good)).toBeNull();
    expect(config.maxConcurrentTasks).toBe(9);
  });
});
