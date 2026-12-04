// Settings for tests: the areas in memory, all off unless named.
import type { SettingsArea } from "@hardness/contracts";

import { Settings, type SettingsStore, type StoredArea } from "@hardness/application/projects";

export function memorySettings(): SettingsStore {
  const areas = new Map<SettingsArea, StoredArea>();
  return {
    all: async () => [...areas.values()].map((area) => ({ ...area })),
    seed: async (given) => {
      for (const { area, enabled } of given) {
        const now = areas.get(area);
        if (!now) areas.set(area, { area, rev: 1, enabled, values: {} });
        else if (now.enabled === null) areas.set(area, { ...now, rev: now.rev + 1, enabled });
      }
    },
    write: async (area, rev, next) => {
      if ((areas.get(area)?.rev ?? 0) !== rev) return null;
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
