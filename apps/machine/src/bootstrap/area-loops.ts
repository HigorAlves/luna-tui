// Starts every area's loops in the areas' order and stops them in the reverse one. A loop with a `gate` runs only while that settings area is on, and
// starts or stops as it changes. One that fails is logged; the others still start or stop.
import { DomainLoops } from "../application/domain-loops.ts";
import type { Settings } from "../application/settings.ts";
import type { Area, AreaLoop } from "../adapters/http/area.ts";

export async function startAreaLoops(areas: readonly Area[], settings: Pick<Settings, "enabled" | "onChange">, warn?: (line: string, error: unknown) => void): Promise<{ stop: () => Promise<void> }> {
  const each: Array<{ gate: AreaLoop["gate"]; loops: DomainLoops }> = [];
  for (const area of areas) {
    for (const loop of area.loops ?? []) {
      const { gate } = loop;
      each.push({ gate, loops: new DomainLoops({ name: area.id, enabled: () => gate === undefined || settings.enabled(gate), loops: [loop], ...(warn ? { warn } : {}) }) });
    }
  }
  const off = settings.onChange(async (change) => {
    for (const { gate, loops } of each) if (gate === change.area) await loops.reconcile();
  });
  for (const { loops } of each) await loops.reconcile();
  return {
    stop: async () => {
      off();
      for (const { loops } of each.reverse()) await loops.close();
    },
  };
}
