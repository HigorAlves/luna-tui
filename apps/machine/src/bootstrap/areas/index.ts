// The areas of RFC 0015, in the order their routes are mounted. An area is one factory in this folder; adding one is its import and one line in `AREAS`.
import { homedir } from "node:os";

import { machineProjectSecrets } from "../../../../../packages/adapters/src/credentials/project-secrets.ts";
import type { Area } from "../../../../../packages/adapters/src/http/area.ts";
import type { Machine } from "../machine.ts";
import { jiraFailure } from "../../../../../packages/adapters/src/http/routes/jira/jira.errors.ts";
import { jiraIssuesRoutes } from "../../../../../packages/adapters/src/http/routes/jira/jira-issues.routes.ts";
import { BadCursorError } from "../../../../../packages/application/src/jira/jira-issues.ts";
import { keptSends } from "../../../../../packages/application/src/jira/jira-sends-kept.ts";
import { keptSendOnce } from "../../../../../packages/application/src/ops/send-once-kept.ts";
import { githubArea } from "./github.ts";
import { sessionPrReader } from "../../../../../packages/application/src/tickets/session-prs.ts";
import { inboxOf, opsOf } from "../inbox.ts";
import { projectsArea } from "./projects.ts";
import { settingsArea } from "./settings.ts";
import { streamArea } from "./stream.ts";
import { ticketsArea } from "./tickets.ts";

export type { Area, AreaLoop, CapabilityArea } from "../../../../../packages/adapters/src/http/area.ts";

/** What a factory is given: every part of the machine. It is built once everything else is, so a part may be read as the factory runs. */
export type AreaDeps = Machine;
export type AreaFactory = (deps: AreaDeps) => Area;

export const AREAS: readonly AreaFactory[] = [
  settingsArea,
  (m) => streamArea({ db: m.db, databaseUrl: m.config.databaseUrl, bus: m.bus, pipeline: m.pipeline, stateDir: m.config.stateDir, serialize: m.serialize, machineSecrets: m.secretsNow, repoSecrets: machineProjectSecrets(m.config.credentialsDir, (repoPath) => m.policies.settings.keyOf(repoPath), homedir()), idempotency: m.idempotency }),
  (m) =>
    githubArea({
      store: m.live.accounts,
      picks: m.live.picks,
      github: m.github,
      pulls: m.pulls,
      once: keptSendOnce(m.idempotency),
      enabled: () => m.settings.enabled("github"),
      // Git is answered as the account of the repository it names. Started while the machine is built (`build.ts`): the pipeline goes on with its runs then.
      // Stopped by `start.ts` after the pipeline, never with the areas: a run that is stopping still pushes.
      loops: [{ name: "git credentials", start: () => m.gitCredentials.start(), stop: () => {} }],
    }),
  (m) => ({
    id: "jira",
    routes: jiraIssuesRoutes({ issues: m.jira.issues, sends: keptSends(m.idempotency) }),
    // The watch and the intake run with their domain (`domains.ts`), which starts them again for another credential.
    loops: m.jira.loops.filter((loop) => loop.gate === "tickets"),
    capabilities: () => m.jira.capability(),
    // Its own routers answer a cursor that does not fit; here it is nobody's.
    onError: (error, c) => (error instanceof BadCursorError ? null : jiraFailure(c, error)),
  }),
  (m) => {
    let starting: Promise<unknown> = Promise.resolve();
    return {
      id: "slack",
      // Not gated here: the hub goes by the area's switch itself, and the retention of Slack's text runs whatever the switch says. Its first call to each
      // workspace is not waited for: one that hangs keeps no other loop from starting.
      loops: [
        {
          name: "slack",
          start: () => void (starting = m.slack.loops.start().catch((error: unknown) => console.warn("slack: the workspaces did not start", error))),
          stop: () => m.slack.loops.stop(),
          settled: () => starting.then(() => m.slack.loops.settled()),
        },
      ],
    };
  },
  inboxOf,
  opsOf,
  // The planner's entities reach the stream through its change feed; a budget has no row there, and is said at once.
  projectsArea,
  (m) => ticketsArea({ stores: m.ticketStores, pipeline: m.pipeline, bus: m.bus, serialize: m.serialize, repoOf: m.repoAddressOf, repos: m.addressedRepos, enabled: () => m.settings.enabled("planner"), prReader: sessionPrReader(m.github), prReady: () => m.live.has("github"), idempotency: m.idempotency, send: (message) => void (message.type === "budgets.changed" && m.bus.publish(message)) }),
];

/** What the OpenAPI document is built from: every area, over a machine nothing of which is called. */
export const openApiParts = () => {
  const machine = unusedMachine();
  return { areas: buildAreas(machine), idempotency: machine.idempotency };
};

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
