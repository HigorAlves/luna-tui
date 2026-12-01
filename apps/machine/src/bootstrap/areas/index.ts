// The areas of RFC 0014, in the order their routes are mounted. An area is one factory in this folder; adding one is its import and one line in `AREAS`.
import { homedir } from "node:os";

import { repoSecrets } from "../../adapters/credentials/repo-secrets.ts";
import type { Area } from "../../adapters/http/area.ts";
import type { Machine } from "../machine.ts";
import { settingsArea } from "./settings.ts";
import { streamArea } from "./stream.ts";

export type { Area, AreaLoop, CapabilityArea } from "../../adapters/http/area.ts";

/** What a factory is given: every part of the machine. It is built once everything else is, so a part may be read as the factory runs. */
export type AreaDeps = Machine;
export type AreaFactory = (deps: AreaDeps) => Area;

export const AREAS: readonly AreaFactory[] = [
  settingsArea,
  (m) => streamArea({ db: m.db, databaseUrl: m.config.databaseUrl, bus: m.bus, pipeline: m.pipeline, stateDir: m.config.stateDir, serialize: m.serialize, machineSecrets: m.secretsNow, repoSecrets: repoSecrets({ home: homedir() }), idempotency: m.idempotency }),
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
