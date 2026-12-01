// Entry point for `pnpm dev`: migrates the database, recovers tasks a previous run left mid-stage, then serves the API on localhost.
import { serveApi } from "./bootstrap/api.ts";
import { startAreaLoops } from "./bootstrap/area-loops.ts";
import { buildMachine } from "./bootstrap/build.ts";
import { startHousekeeping } from "./bootstrap/housekeeping.ts";
import { startLoops } from "./bootstrap/loops.ts";
import { loadConfig } from "./config.ts";

const { m, domains } = await buildMachine(loadConfig(), { beforeServices: startHousekeeping });
const server = serveApi(m);
const loops = startLoops(m);
await domains.start();
const areaLoops = await startAreaLoops(m.areas, m.settings);

async function shutdown(): Promise<void> {
  loops.stop();
  await domains.stop();
  await areaLoops.stop();
  m.pipeline.stopSupervisor();
  server.close();
  await m.pipeline.shutdown();
  await m.telemetry.flush();
  await m.db.destroy();
  process.exit(0);
}
process.once("SIGINT", shutdown);
process.once("SIGTERM", shutdown);
