// The fixed settings over a real config: the rest of settings/machine is tested where its code lives (packages/application/src/projects).
import { describe, expect, it } from "vitest";

import { loadConfig } from "../../config.ts";
import { fixedSettings } from "@hardness/application/projects";

// Secrets in the environment, as a real machine has them: a config written by hand in a test would hold none.
const env = { HOME: "/h", DATABASE_URL: "postgres://u:pw@db/x", MACHINE_API_TOKEN: "t0k3n-value-xyz" };

describe("settings/machine", () => {
  it("names the structural settings read-only, each a restart away, and no secret's value", () => {
    const fixed = fixedSettings(loadConfig(env));
    expect(fixed.every((entry) => entry.restart === true)).toBe(true);
    expect(fixed.find((entry) => entry.name === "DATABASE_URL")).toEqual({ name: "DATABASE_URL", value: null, restart: true });
    expect(fixed.find((entry) => entry.name === "MACHINE_API_TOKEN")?.value).toBeNull();
    expect(fixed.find((entry) => entry.name === "MACHINE_PORT")?.value).toBe("4317");
    expect(JSON.stringify(fixed)).not.toMatch(/pw@|t0k3n/);
  });
});
