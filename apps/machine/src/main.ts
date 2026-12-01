// Entry point for `pnpm dev`: migrates the database, recovers tasks a previous run left mid-stage, then serves the API on localhost.
// Each bootstrap module builds one part of the machine, in this order; `bootstrap/machine.ts` says how a part reads one that is built later.
import { serveApi } from "./bootstrap/api.ts";
import { startAreaLoops } from "./bootstrap/area-loops.ts";
import { buildAreas } from "./bootstrap/areas/index.ts";
import { buildBase } from "./bootstrap/base.ts";
import { buildCompliance } from "./bootstrap/compliance.ts";
import { buildDomains } from "./bootstrap/domains.ts";
import { startHousekeeping } from "./bootstrap/housekeeping.ts";
import { startLoops } from "./bootstrap/loops.ts";
import { newMachine } from "./bootstrap/machine.ts";
import { buildPacks } from "./bootstrap/packs.ts";
import { buildPipeline } from "./bootstrap/pipeline.ts";
import { buildPulls } from "./bootstrap/pulls.ts";
import { buildRunners } from "./bootstrap/runners.ts";
import { buildServices } from "./bootstrap/services.ts";
import { buildSlack } from "./bootstrap/slack.ts";
import { buildTickets } from "./bootstrap/tickets.ts";
import { buildLive } from "./bootstrap/live.ts";
import { loadConfig } from "./config.ts";

const m = newMachine(loadConfig());
Object.assign(m, await buildBase(m));
Object.assign(m, await buildLive(m));
await startHousekeeping(m);
Object.assign(m, buildServices(m));
Object.assign(m, await buildRunners(m));
Object.assign(m, await buildPipeline(m));
Object.assign(m, buildPulls(m));
Object.assign(m, buildSlack(m));
Object.assign(m, await buildPacks(m));
Object.assign(m, buildTickets(m));
Object.assign(m, buildCompliance(m));
m.areas = buildAreas(m);
const domains = buildDomains(m);
const server = serveApi(m, m.areas);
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
