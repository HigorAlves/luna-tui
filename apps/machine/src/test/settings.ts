// Settings for tests: the areas in memory, all off unless named.
import { type AreaSettings, type SettingsArea } from "@hardness/contracts";

import { Settings, type SettingsStore } from "../application/settings.ts";

export function memorySettings(): SettingsStore {
  const areas = new Map<SettingsArea, AreaSettings>();
  return {
    all: async () => [...areas.values()].map((area) => ({ ...area })),
    seed: async (given) => {
      for (const { area, enabled } of given) if (!areas.has(area)) areas.set(area, { area, rev: 1, enabled, values: {} });
    },
    write: async (area, rev, next) => {
      const now = areas.get(area);
      if (!now || now.rev !== rev) return null;
      const written = { area, rev: rev + 1, ...next };
      areas.set(area, written);
      return { ...written };
    },
  };
}

export async function testSettings(on: readonly SettingsArea[] = []): Promise<Settings> {
  const settings = new Settings(memorySettings());
  await settings.open((area) => on.includes(area));
  return settings;
}
