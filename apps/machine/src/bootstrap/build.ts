// The whole machine, built in order and started by nobody: `main.ts` serves it and starts its loops, a test only looks at it.
// Each module builds one part; `machine.ts` says how a part reads one that is built later.
import type { Config } from "../config.ts";
import { buildAreas } from "./areas/index.ts";
import { buildBase } from "./base.ts";
import { buildCompliance } from "./compliance.ts";
import { buildDomains } from "./domains.ts";
import { buildLive } from "./live.ts";
import { type Machine, type Seams, newMachine } from "./machine.ts";
import { buildPacks } from "./packs.ts";
import { buildPipeline } from "./pipeline.ts";
import { buildPulls } from "./pulls.ts";
import { buildRunners } from "./runners.ts";
import { buildServices } from "./services.ts";
import { buildSlack } from "./slack.ts";
import { buildTickets } from "./tickets.ts";

/** `beforeServices` runs once the database, the settings and the credentials are there (the housekeeping). */
export async function buildMachine(config: Config, options: { seams?: Seams; beforeServices?: (m: Machine) => Promise<void> } = {}): Promise<{ m: Machine; domains: ReturnType<typeof buildDomains> }> {
  const m = newMachine(config, options.seams);
  Object.assign(m, await buildBase(m));
  Object.assign(m, await buildLive(m));
  await options.beforeServices?.(m);
  Object.assign(m, buildServices(m));
  Object.assign(m, await buildRunners(m));
  // Before the pipeline, which goes on with the runs it finds: their git asks for its account.
  await m.gitCredentials.start();
  Object.assign(m, await buildPipeline(m));
  Object.assign(m, buildPulls(m));
  Object.assign(m, buildSlack(m));
  Object.assign(m, await buildPacks(m));
  Object.assign(m, buildTickets(m));
  Object.assign(m, buildCompliance(m));
  m.areas = buildAreas(m);
  return { m, domains: buildDomains(m) };
}
