// The Slack area: every configured workspace (the hub), its settings, and the retention of Slack text. Deps in, `{ routes, loops }` out.
// `main.ts` does not use it yet: the credentials and the settings store come from the foundation.
import { mkdir, readFile } from "node:fs/promises";

import { SocketMode } from "../../adapters/slack/socket-mode.ts";
import { createSlack } from "../../adapters/slack/web-api.ts";
import { PgSlackRetention } from "../../adapters/persistence/slack-retention.ts";
import { PgSlackStore } from "../../adapters/persistence/slack-store.ts";
import { PgSlackWorkspaces } from "../../adapters/persistence/slack-workspaces.ts";
import type { RouteDeps } from "../../adapters/http/routes/kit.ts";
import { type SlackIdempotency, slackRoutes } from "../../adapters/http/routes/slack.routes.ts";
import { type SlackCredentialRow, type SlackCredentials, SlackHub, type SlackHubOptions } from "../../application/slack-hub.ts";
import { SlackRetention, type SlackRetentionOptions, type SlackRetentionStore } from "../../application/slack-retention.ts";
import { type LegacySlackConfig, type SlackSettingsPort, SlackSettingsReader } from "../../application/slack-settings.ts";
import type { SlackStore } from "../../application/slack-store.ts";
import type { SlackWorkspaceStore } from "../../application/slack-workspaces.ts";
import { messageOf } from "../../application/slack.ts";
import type { DataSource } from "typeorm";

export interface SlackStores {
  all: SlackStore;
  of: (workspace: string) => SlackStore;
  workspaces: SlackWorkspaceStore;
  retention: SlackRetentionStore;
}

export const pgSlackStores = (db: DataSource): SlackStores => ({ all: new PgSlackStore(db), of: (workspace) => new PgSlackStore(db, workspace), workspaces: new PgSlackWorkspaces(db), retention: new PgSlackRetention(db) });

export interface SlackAreaDeps extends Pick<SlackHubOptions, "claims" | "inbox" | "publish" | "changed"> {
  stores: SlackStores;
  stateDir: string;
  decisions: SlackRetentionOptions["decisions"];
  /** The compliance area's drafts and incidents, whose Slack text the retention clears. */
  complianceDrafts?: SlackRetentionOptions["drafts"];
  incidents?: SlackRetentionOptions["incidents"];
  credentials: SlackCredentials;
  settings: SlackSettingsPort;
  /** What was configured before there were settings. */
  legacy?: LegacySlackConfig;
  idempotency?: SlackIdempotency;
  retentionDays?: number;
  /** Tests pass fakes. */
  client?: SlackHubOptions["client"];
  socket?: SlackHubOptions["socket"];
  now?: () => Date;
}

/** The environment's Slack tokens as the one credential `env-slack`: what the credential store answers until it holds one of its own. */
export function envSlackCredentials(tokens: { userToken: string | null; appToken: string | null; botToken: string | null }): SlackCredentials {
  const row: SlackCredentialRow = { id: "env-slack", source: "env", ...tokens, identity: null };
  return { list: async () => (tokens.userToken || tokens.botToken ? [row] : []), onChange: () => () => {}, report: async () => {} };
}

export function slackArea(deps: SlackAreaDeps) {
  const { stores } = deps;
  const settings = new SlackSettingsReader({
    port: deps.settings,
    workspaces: stores.workspaces,
    files: { read: (path) => readFile(path, "utf8").catch((error: NodeJS.ErrnoException) => (error.code === "ENOENT" ? null : Promise.reject(error))) },
    ...(deps.legacy ? { legacy: deps.legacy } : {}),
    ...(deps.now ? { now: deps.now } : {}),
  });
  const hub = new SlackHub({
    credentials: deps.credentials,
    settings,
    states: stores.workspaces,
    storeFor: stores.of,
    allStore: stores.all,
    client: deps.client ?? ((token) => createSlack(token)),
    socket: deps.socket ?? (({ openSocket, onEvent, onState }) => new SocketMode({ openSocket, onEvent, onState })),
    inbox: deps.inbox,
    claims: deps.claims,
    publish: deps.publish,
    changed: deps.changed,
    ...(deps.now ? { now: deps.now } : {}),
  });
  const retention = new SlackRetention({ store: stores.retention, decisions: deps.decisions, stateDir: deps.stateDir, ...(deps.complianceDrafts ? { drafts: deps.complianceDrafts } : {}), ...(deps.incidents ? { incidents: deps.incidents } : {}), ...(deps.retentionDays !== undefined ? { retentionDays: deps.retentionDays } : {}), ...(deps.now ? { now: deps.now } : {}) });
  return {
    hub,
    settings,
    retention,
    routes: (kit: Pick<RouteDeps, "serialize">) => slackRoutes({ slack: hub, serialize: kit.serialize, ...(deps.idempotency ? { slackIdempotency: deps.idempotency } : {}) }),
    loops: {
      start: async (): Promise<void> => {
        await mkdir(deps.stateDir, { recursive: true });
        // A rules file that cannot be read keeps the loops off (default rules would store what a person muted); the minute tick tries again.
        await settings.importOnce().catch((error: unknown) => console.warn(`slack settings: the old rules were not read: ${messageOf(error)}`));
        await hub.reconcile();
        hub.start();
        retention.start();
      },
      stop: (): void => {
        hub.stop();
        retention.stop();
      },
      /** Resolves once the passes under way have ended; none of them writes after `stop`. */
      settled: async (): Promise<void> => void (await Promise.allSettled([hub.settled(), retention.settled()])),
    },
  };
}
