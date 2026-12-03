// Starts every area's loops in the areas' order and stops them in the reverse one. A loop with a `gate` runs only while that settings area is on, and
// starts or stops as it changes. One that fails is logged; the others still start or stop.
import { DomainLoops } from "@hardness/application/projects";
import type { Settings } from "@hardness/application/projects";
import type { Area, AreaLoop } from "@hardness/adapters/http";

export async function startAreaLoops(areas: readonly Area[], settings: Pick<Settings, "enabled" | "onChange">, warn?: (line: string, error: unknown) => void, settleMs?: number): Promise<{ stop: () => Promise<void> }> {
  const each: Array<{ gate: AreaLoop["gate"]; loops: DomainLoops }> = [];
  for (const area of areas) {
    for (const loop of area.loops ?? []) {
      const { gate } = loop;
      each.push({ gate, loops: new DomainLoops({ name: area.id, enabled: () => gate === undefined || settings.enabled(gate), loops: [loop], ...(settleMs === undefined ? {} : { settleMs, closeMs: settleMs }), ...(warn ? { warn } : {}) }) });
    }
  }
  const off = settings.onChange(async (change) => {
    // Together: one that takes its time to end does not keep the others running.
    await Promise.all(each.filter(({ gate }) => gate === change.area).map(({ loops }) => loops.reconcile()));
  });
  for (const { loops } of each) await loops.reconcile();
  return {
    stop: async () => {
      off();
      const closing: Array<Promise<void>> = [];
      for (const { loops } of each.reverse()) closing.push(loops.close());
      await Promise.all(closing);
    },
  };
}
