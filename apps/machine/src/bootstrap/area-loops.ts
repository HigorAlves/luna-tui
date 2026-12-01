// Starts every area's loops in the areas' order and stops them in the reverse one. One that fails is logged; the others still start or stop.
import type { Area } from "../adapters/http/area.ts";

export async function startAreaLoops(areas: readonly Area[], say: (line: string, error: unknown) => void = (line, error) => console.warn(line, error)): Promise<{ stop: () => Promise<void> }> {
  const started: Array<{ id: string; name: string; stop: () => void | Promise<void> }> = [];
  for (const area of areas) {
    for (const loop of area.loops ?? []) {
      try {
        await loop.start();
        started.push({ id: area.id, name: loop.name, stop: () => loop.stop() });
      } catch (error) {
        say(`${area.id}: ${loop.name} did not start`, error);
      }
    }
  }
  return {
    stop: async () => {
      for (const loop of started.reverse()) {
        try {
          await loop.stop();
        } catch (error) {
          say(`${loop.id}: ${loop.name} did not stop`, error);
        }
      }
    },
  };
}
