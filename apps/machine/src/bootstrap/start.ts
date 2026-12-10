// Starts what `buildMachine` built, and stops all of it: once `stop` resolves, nothing calls the database or a service any more.
import { startAreaLoops } from "./area-loops.ts";
import type { buildDomains } from "./domains.ts";
import { startLoops } from "./loops.ts";
import type { Machine } from "./machine.ts";
import { unwatchedNotes } from "./unwatched-notes.ts";

export interface Running {
  stop(): Promise<void>;
}

/** `beforeClosing` runs once the loops have stopped and before the pipeline does (the server stops listening). */
export async function startMachine(m: Machine, domains: ReturnType<typeof buildDomains>, options: { beforeClosing?: () => void } = {}): Promise<Running> {
  const loops = startLoops(m);
  await domains.start();
  const notes = unwatchedNotes(m);
  await notes.look();
  const areaLoops = await startAreaLoops(m.areas, m.settings);
  return {
    stop: async () => {
      loops.stop();
      m.ticketMachine.stop();
      await Promise.all([domains.stop(), areaLoops.stop(), notes.stop(), m.ticketMachine.settled()]);
      m.pipeline.stopSupervisor();
      options.beforeClosing?.();
      await m.guardJudge.server?.close();
      await m.pipeline.shutdown();
      // Only now: a run that was stopping may still have pushed, and git with no answer here would ask the person's own login.
      await m.gitCredentials.stop();
      await m.telemetry.flush();
      await m.db.destroy();
    },
  };
}
