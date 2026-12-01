// The areas of RFC 0015, in the order their routes are mounted. An area is one factory in this folder; adding one is its import and one line in `AREAS`.
import { homedir } from "node:os";

import { repoSecrets } from "../../adapters/credentials/repo-secrets.ts";
import type { Area } from "../../adapters/http/area.ts";
import type { Machine } from "../machine.ts";
import { keptSendOnce } from "../../application/send-once-kept.ts";
import { githubArea } from "./github.ts";
import { sessionPrReader } from "../../application/session-prs.ts";
import { settingsArea } from "./settings.ts";
import { streamArea } from "./stream.ts";
import { ticketsArea } from "./tickets.ts";

export type { Area, AreaLoop, CapabilityArea } from "../../adapters/http/area.ts";

/** What a factory is given: every part of the machine. It is built once everything else is, so a part may be read as the factory runs. */
export type AreaDeps = Machine;
export type AreaFactory = (deps: AreaDeps) => Area;

export const AREAS: readonly AreaFactory[] = [
  settingsArea,
  (m) => streamArea({ db: m.db, databaseUrl: m.config.databaseUrl, bus: m.bus, pipeline: m.pipeline, stateDir: m.config.stateDir, serialize: m.serialize, machineSecrets: m.secretsNow, repoSecrets: repoSecrets({ home: homedir() }), idempotency: m.idempotency }),
  (m) =>
    githubArea({
      store: m.live.accounts,
      picks: m.live.picks,
      github: m.github,
      pulls: m.pulls,
      once: keptSendOnce(m.idempotency),
      enabled: () => m.settings.enabled("github"),
      // Git is answered as the account of the repository it names. Started while the machine is built (`build.ts`): the pipeline goes on with its runs then.
      loops: [{ name: "git credentials", start: () => m.gitCredentials.start(), stop: () => m.gitCredentials.stop() }],
    }),
  // The planner's entities reach the stream through its change feed; a budget has no row there, and is said at once.
  (m) => ticketsArea({ stores: m.ticketStores, pipeline: m.pipeline, bus: m.bus, serialize: m.serialize, repoOf: m.repoAddressOf, repos: m.addressedRepos, enabled: () => m.settings.enabled("planner"), prReader: sessionPrReader(m.github), prReady: () => m.live.has("github"), send: (message) => void (message.type === "budgets.changed" && m.bus.publish(message)) }),
];

export const buildAreas = (deps: AreaDeps): Area[] => AREAS.map((area) => area(deps));

/** A machine no part of which is ever called, for what only reads an area's routes (the OpenAPI document and its tests): any property, call or `new` on it answers itself. */
export function unusedMachine(): AreaDeps {
  const unused: unknown = new Proxy(function () {}, {
    get: (_, key) => (key === Symbol.toPrimitive ? () => "unused" : key === "then" ? undefined : key === Symbol.iterator ? function* () {} : unused),
    apply: () => unused,
    construct: () => unused as object,
  });
  return unused as AreaDeps;
}
