// The Slack area: every configured workspace (the hub), its settings, and the retention of Slack text. Deps in, `{ routes, loops }` out.
// Its routes are the core ones (`routes/slack.routes.ts`), which answer with the hub.
import { mkdir, readFile } from "node:fs/promises";

import { SocketMode } from "../../../../../packages/adapters/src/slack/socket-mode.ts";
import { createSlack } from "../../../../../packages/adapters/src/slack/web-api.ts";
import { PgSlackRetention } from "../../../../../packages/adapters/src/persistence/slack/slack-retention.ts";
import { PgSlackStore } from "../../../../../packages/adapters/src/persistence/slack/slack-store.ts";
import { PgSlackWorkspaces } from "../../../../../packages/adapters/src/persistence/slack/slack-workspaces.ts";
import { type SlackCredentialRow, type SlackCredentials, SlackHub, type SlackHubOptions } from "../../../../../packages/application/src/slack/slack-hub.ts";
import { SlackRetention, type SlackRetentionOptions, type SlackRetentionStore } from "../../../../../packages/application/src/slack/slack-retention.ts";
import { type LegacySlackConfig, type SlackSettingsPort, SlackSettingsReader } from "../../../../../packages/application/src/slack/slack-settings.ts";
import type { SlackStore } from "../../../../../packages/application/src/slack/slack-store.ts";
import type { SlackWorkspaceStore } from "../../../../../packages/application/src/slack/slack-workspaces.ts";
import { messageOf } from "../../../../../packages/application/src/slack/slack.ts";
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
  const retention = new SlackRetention({ store: stores.retention, decisions: deps.decisions, stateDir: deps.stateDir, ...(deps.complianceDrafts ? { drafts: deps.complianceDrafts } : {}), ...(deps.incidents ? { incidents: deps.incidents } : {}), ...(deps.now ? { now: deps.now } : {}),
    // Read at each pass: the machine's retention may change while it runs.
    get retentionDays() {
      return deps.retentionDays;
    },
  });
  return {
    hub,
    settings,
    retention,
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
