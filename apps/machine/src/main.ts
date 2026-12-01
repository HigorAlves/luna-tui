// Entry point for `pnpm dev`: migrates the database, recovers tasks a previous run left mid-stage, then serves the API on localhost.
import { serveApi } from "./bootstrap/api.ts";
import { buildMachine } from "./bootstrap/build.ts";
import { startHousekeeping } from "./bootstrap/housekeeping.ts";
import { startMachine } from "./bootstrap/start.ts";
import { loadConfig } from "./config.ts";

const { m, domains } = await buildMachine(loadConfig(), { beforeServices: startHousekeeping });
const server = serveApi(m);
const running = await startMachine(m, domains, { beforeClosing: () => void server.close() });

async function shutdown(): Promise<void> {
  await running.stop();
  process.exit(0);
}
process.once("SIGINT", shutdown);
process.once("SIGTERM", shutdown);
