import { describe, expect, it } from "vitest";

import { CONSUMED_FROM, FACTORY_DEFAULTS, factoryConfigOf } from "../config-v22.ts";
import { LunaConfig } from "../../stage/stage.ts";

describe("sandbox.prepare: the commands that run once after an install", () => {
  const ok = (raw: unknown) => LunaConfig.safeParse(raw);

  it("is empty by default, so a repository that sets nothing gets no step, and is read by the machine", () => {
    expect(FACTORY_DEFAULTS.sandbox.prepare).toEqual([]);
    expect(CONSUMED_FROM["sandbox.prepare"]).toBe(11);
  });

  it("takes a list of command lines over the default and leaves the other sandbox settings", () => {
    const merged = factoryConfigOf({ sandbox: { prepare: ["pnpm build:libs", "pnpm run codegen"] } }).sandbox;
    expect(merged.prepare).toEqual(["pnpm build:libs", "pnpm run codegen"]);
    expect(merged).toMatchObject({ cpu: 2, memory_gb: 4, install: { run: "on", scripts: "off" } });
  });

  it("validates each entry like a check's command: a non-empty line of bounded length, in a bounded list", () => {
    expect(ok({ sandbox: { prepare: ["pnpm build:libs"] } }).success).toBe(true);
    expect(ok({ sandbox: { prepare: [""] } }).success).toBe(false);
    expect(ok({ sandbox: { prepare: ["   "] } }).success).toBe(false);
    expect(ok({ sandbox: { prepare: ["x".repeat(2001)] } }).success).toBe(false);
    expect(ok({ sandbox: { prepare: Array.from({ length: 11 }, (_, i) => `step ${i}`) } }).success).toBe(false);
    expect(ok({ sandbox: { prepare: "pnpm build" } }).success).toBe(false);
    expect(ok({ sandbox: { prepare: [7] } }).success).toBe(false);
  });
});
