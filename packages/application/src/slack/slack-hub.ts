// Every configured Slack workspace at once: one client, socket, inbox, cursor, backoff and error each, so one that fails never blanks the
// others. A write goes to the workspace it names; one that names none goes to the only one configured, or nowhere. The loops run only while
// `settings/slack` is enabled; a person's click does not need it.
import type { SlackItem, SlackItemPatch, SlackMetrics, SlackRelationInput, SlackSnapshot, SlackTaskInput, SlackThread, SlackTriageRuns, SlackWatch, SlackWatchInput, SlackWatchPatch, SlackWorkspace } from "@hardness/contracts";

import type { SocketEvent, SocketState } from "@hardness/adapters/slack";
import { slackItemId, slackRef } from "@hardness/domain/slack";
import { vipOf } from "@hardness/domain/slack";
import { rulesOf } from "@hardness/domain/slack";
import type { TaskRow } from "@hardness/domain/tasks";
import { type ChannelClaims, WorkspaceClaims } from "./channel-claims.ts";
import { NoItemError, NoWatchError, SlackInbox, type SlackInboxOptions, type SlackInboxPort, slackMetrics } from "./slack-inbox.ts";
import { SlackSender, type Tap } from "./slack-send.ts";
import { type HotPort, hotPort } from "@application/ops/hot-port.ts";
import type { SlackSettingsReader } from "./slack-settings.ts";
import type { SlackStore } from "./slack-store.ts";
import type { SlackIdentity, SlackWorkspaceStore } from "./slack-workspaces.ts";
import { type ChannelInfo, NoSlackTokenError, type Slack, type SlackMe, type Usergroup, messageOf, noTokenSlack } from "./slack.ts";
import type { ThreadRepliesOptions } from "./threads.ts";
import { MINUTE_MS, Ticker } from "@application/inbox/ticker.ts";

/** A Slack credential as the store hands it to the machine, in process and nowhere else. */
export interface SlackCredentialRow {
  id: string;
  source: "store" | "env" | "file";
  /** Null for an install that has only a bot token. */
  userToken: string | null;
  appToken: string | null;
  botToken: string | null;
  /** Who the secret that is stored now belongs to, when a test or a call said so. */
  identity: SlackIdentity | null;
}

/** The credential store's Slack part (the foundation's). */
export interface SlackCredentials {
  list(): Promise<SlackCredentialRow[]>;
  onChange(listener: () => void): () => void;
  /** What a first call said of a credential: who it is, or a `problem` code of the contract. */
  report(id: string, result: { identity: SlackIdentity } | { problem: "unauthorized" | "missing_scope" | "unreachable" | "rate_limited" | "identity_taken" }): Promise<void>;
}

/** Several workspaces are configured and the write names none: 409 `workspace_required`. */
export class WorkspaceRequiredError extends Error {
  constructor() {
    super("several Slack workspaces are configured: name one (its team id) as `workspace`");
    this.name = "WorkspaceRequiredError";
  }
}

/** A token whose workspace nobody has said yet, and Slack did not say when asked: 409 `workspace_unknown`. */
export class WorkspaceUnknownError extends Error {
  constructor(why: string) {
    super(`Slack has not said which workspace the token is for: ${why}`);
    this.name = "WorkspaceUnknownError";
  }
}

/** The named workspace is not configured: 404 `no_workspace`. */
export class UnknownWorkspaceError extends Error {
  constructor(id: string) {
    super(`no Slack workspace ${id} is configured`);
    this.name = "UnknownWorkspaceError";
  }
}

/** The id names one workspace and the request another: 400 `workspace_mismatch`. */
export class WorkspaceMismatchError extends Error {
  constructor(id: string, workspace: string) {
    super(`${id} is not an item of workspace ${workspace}`);
    this.name = "WorkspaceMismatchError";
  }
}

/** What one workspace's inbox is built with, beyond what the hub gives it. */
export type InboxParts = Pick<SlackInboxOptions, "triager" | "findTask" | "linkPr" | "createTask"> & Partial<Pick<SlackInboxOptions, "tickets" | "resolveRepo" | "assessor" | "drafter" | "actions" | "truth" | "drafts" | "onTriaged" | "cardAddress" | "retentionDays">>;

export interface SocketFactoryInput {
  workspace: string;
  appToken: string;
  openSocket: () => Promise<string>;
  onEvent: (event: SocketEvent) => void;
  onState: (state: SocketState) => void;
}

export interface SlackHubOptions {
  credentials: SlackCredentials;
  settings: SlackSettingsReader;
  states: SlackWorkspaceStore;
  /** One workspace's rows (`""`: those from before several workspaces that nobody took). */
  storeFor: (workspace: string) => SlackStore;
  /** Every workspace's rows, by id. */
  allStore: SlackStore;
  /** A client of one token. */
  client: (token: string) => Slack;
  socket: (input: SocketFactoryInput) => { start(): Promise<void>; stop(): void };
  /** The parts of one workspace's inbox that need its own port (the conversation chain, the drafter). */
  inbox: (context: { workspace: string; slack: Slack; claims: WorkspaceClaims; isVip: (author: { id: string; name: string }) => boolean }) => InboxParts;
  claims: Pick<ChannelClaims, "refresh" | "repoOf" | "claimed" | "configOf">;
  /** The whole snapshot, for the TUI (`slack.items`). */
  publish: (snapshot: SlackSnapshot) => void;
  /** One workspace's items, watches or state changed (`slack.changed`). */
  changed: (workspace: string) => void;
  now?: () => Date;
}

interface Runtime {
  id: string;
  name: string;
  credential: SlackCredentialRow | null;
  /** The client, behind a port that stays the same: a new token is used at once, and a pass that began stays on the one it began with. */
  hot: HotPort<Slack>;
  /** Slack itself said who the token is for; false while only the stored identity says so. */
  confirmed: boolean;
  inbox: SlackInbox;
  sender: SlackSender;
  claims: WorkspaceClaims;
  socket: { appToken: string; stop(): void } | null;
}

const DAY_MS = 24 * 60 * 60_000;
/** What a credential with no workspace waits for while the area is off: nothing is asked of a service that is off. */
const NOT_ASKED = "not asked who it is while settings/slack is off";
/** A digest is sent at its time or up to this long after (the machine slept), never hours late. */
const DIGEST_LATE_MIN = 60;

const tsOf = (date: Date): string => (date.getTime() / 1000).toFixed(6);
const identityOf = (me: SlackMe): SlackIdentity | null => (me.team ? { teamId: me.team.id, teamName: me.team.name, url: me.team.url, userId: me.id, userName: me.name } : null);

function problemOf(error: unknown): "unauthorized" | "missing_scope" | "unreachable" | "rate_limited" {
  const text = messageOf(error);
  if (/rate ?limit/i.test(text)) return "rate_limited";
  if (/missing_scope/i.test(text)) return "missing_scope";
  if (/auth|token|401|revoked|inactive/i.test(text)) return "unauthorized";
  return "unreachable";
}

const sameTokens = (a: SlackCredentialRow, b: SlackCredentialRow): boolean => a.userToken === b.userToken && a.appToken === b.appToken && a.botToken === b.botToken;

export class SlackHub implements SlackInboxPort {
  private readonly runtimes = new Map<string, Runtime>();
  /** Credentials with no workspace: what their first call said, or that another credential reads theirs. */
  private pending = new Map<string, string>();
  /** The rows from before several workspaces that no workspace took. Its port has no token: they can be cleared and snoozed, never answered. */
  private readonly old: SlackInbox;
  private readonly clock = new Ticker(() => void this.tick().catch((error: unknown) => console.warn(`slack: ${messageOf(error)}`)), MINUTE_MS);
  private readonly adopted = new Set<string>();
  private chain: Promise<unknown> = Promise.resolve();
  private readonly unsubscribe: Array<() => void> = [];
  private readonly now: () => Date;
  private stopped = false;

  constructor(private readonly options: SlackHubOptions) {
    this.now = options.now ?? (() => new Date());
    this.old = this.inboxOf("", noTokenSlack(), new WorkspaceClaims(options.claims, () => false));
    this.unsubscribe.push(options.credentials.onChange(() => void this.reconcile().catch((error: unknown) => console.warn(`slack: ${messageOf(error)}`))));
    this.unsubscribe.push(options.settings.onChange(() => void this.changed().catch((error: unknown) => console.warn(`slack: ${messageOf(error)}`))));
  }

  /** The area's switch: the loops and every send the machine makes by itself. */
  get enabled(): boolean {
    return this.options.settings.enabled;
  }

  /** The workspaces whose inbox is polled now. */
  get running(): string[] {
    return [...this.runtimes.values()].filter((r) => r.inbox.running).map((r) => r.id);
  }

  /** The minute tick: a credential with no identity yet is asked again, and the digest goes out. */
  start(): void {
    this.clock.start();
  }

  stop(): void {
    this.stopped = true;
    this.clock.stop();
    for (const off of this.unsubscribe.splice(0)) off();
    for (const runtime of this.runtimes.values()) this.halt(runtime);
    this.old.stop();
  }

  /** Resolves once the polls and triages under way have ended. */
  async settled(): Promise<void> {
    await Promise.allSettled([this.chain, ...[...this.runtimes.values()].map((r) => r.inbox.settled())]);
  }

  private serially<T>(work: () => Promise<T>): Promise<T> {
    const run = this.chain.then(work, work);
    this.chain = run.catch(() => undefined);
    return run;
  }

  private inboxOf(workspace: string, slack: Slack, claims: WorkspaceClaims, sender?: SlackSender): SlackInbox {
    const { settings, states } = this.options;
    const rules = async () => rulesOf(settings.current(), workspace, workspace ? await states.learned(workspace) : {});
    const parts = this.options.inbox({ workspace, slack, claims, isVip: (author) => this.isVip(workspace, author) });
    return new SlackInbox({
      ...parts,
      slack,
      store: this.options.storeFor(workspace),
      intervalMs: settings.current().intervalSeconds * 1000,
      publish: () => this.republish(workspace),
      markRead: false,
      rulesPath: "",
      socketToken: null,
      claims,
      digest: true,
      externalRetention: true,
      canSend: () => (workspace === "" ? "no workspace has taken this item" : this.runtimes.get(workspace)?.credential?.userToken ? null : "no token for this workspace"),
      workspace: { id: workspace, states, rules },
      ...(sender ? { sender } : {}),
      ...(this.options.now ? { now: this.options.now } : {}),
    });
  }

  /** The switch or the values changed. On, who each credential is for is asked where nobody said. */
  private async changed(): Promise<void> {
    if (this.enabled && this.unsure) return this.reconcile();
    await this.serially(() => this.apply());
  }

  /** Some credential has not said who it is, with the secret it has now. */
  private get unsure(): boolean {
    return this.pending.size > 0 || [...this.runtimes.values()].some((r) => !r.confirmed);
  }

  /** Brings the workspaces in line with the credentials: who each is for, what is new, what changed and what is gone. Slack is asked only while the area is
   *  on, or for a person's click (`ask`): off, what the store knows of a secret is taken, and a credential nobody knows waits. */
  reconcile(ask = this.enabled): Promise<void> {
    return this.serially(async () => {
      if (this.stopped) return;
      let rows: SlackCredentialRow[];
      try {
        rows = await this.options.credentials.list();
      } catch (error) {
        console.warn(`slack: the credentials could not be read: ${messageOf(error)}`);
        return;
      }
      const held = (row: SlackCredentialRow) => [...this.runtimes.values()].find((r) => r.credential?.id === row.id);
      const settled = (row: SlackCredentialRow): Runtime | null => {
        const runtime = held(row);
        return runtime?.confirmed && sameTokens(runtime.credential!, row) ? runtime : null;
      };
      // Asked side by side: a credential whose call hangs delays no other workspace by more than its own time-out.
      const asked = await Promise.all(
        rows.map(async (row) => {
          const token = row.userToken ?? row.botToken;
          if (token === null || settled(row)) return null;
          const client = this.options.client(token);
          if (!ask) return { client, me: null, error: null };
          return { client, ...(await client.me().then((me) => ({ me, error: null }), (error: unknown) => ({ me: null, error }))) };
        }),
      );
      if (this.stopped) return;
      const taken = new Map<string, string>();
      const pending = new Map<string, string>();
      let unknown = false;
      for (const [i, row] of rows.entries()) {
        const same = settled(row);
        if (same) {
          taken.set(same.id, row.id);
          // The same secret entered again: the store forgot whose it is, and Slack need not be asked.
          const state = row.identity ? null : await this.options.states.get(same.id);
          if (state) await this.options.credentials.report(row.id, { identity: { teamId: same.id, teamName: state.name, url: state.url, userId: state.userId, userName: state.userName } }).catch(() => {});
        }
        const answer = asked[i];
        if (same || !answer) continue;
        const { client } = answer;
        const identity = answer.me ? identityOf(answer.me) : null;
        const problem = answer.me ? (identity ? null : "Slack did not say which workspace the token is for") : answer.error === null ? NOT_ASKED : messageOf(answer.error);
        if (answer.error !== null) await this.options.credentials.report(row.id, { problem: problemOf(answer.error) }).catch(() => {});
        const known = identity ?? row.identity;
        if (!known) {
          pending.set(row.id, problem ?? "unknown");
          unknown = true;
          continue;
        }
        if (taken.has(known.teamId)) {
          await this.options.credentials.report(row.id, { problem: "identity_taken" }).catch(() => {});
          continue;
        }
        taken.set(known.teamId, row.id);
        if (identity) await this.options.credentials.report(row.id, { identity }).catch(() => {});
        await this.open(row, client, known, identity !== null);
      }
      this.pending = pending;
      // A workspace no credential reads any more: its loops stop. While a credential has not said who it is, it may be that one's, so it is
      // shown as last read and not taken for removed.
      for (const runtime of [...this.runtimes.values()]) {
        if (taken.has(runtime.id)) continue;
        this.halt(runtime);
        // Its credential is gone: a tap under way ends too.
        runtime.inbox.renewed();
        if (unknown) {
          runtime.credential = null;
          runtime.confirmed = false;
          runtime.hot.swap(noTokenSlack());
        } else this.runtimes.delete(runtime.id);
      }
      for (const state of await this.options.states.all()) {
        if (taken.has(state.id) || state.removedAt) continue;
        if (!unknown) await this.options.states.remove(state.id, this.now());
        else if (!this.runtimes.has(state.id)) this.runtimes.set(state.id, this.runtime(state.id, state.name, null, noTokenSlack(), false));
      }
      await this.apply();
      for (const row of rows) await this.adopt(row, taken);
    });
  }

  private runtime(id: string, name: string, credential: SlackCredentialRow | null, client: Slack, confirmed: boolean): Runtime {
    const hot = hotPort(client);
    const runtime = { id, name, credential, hot, confirmed, socket: null } as unknown as Runtime;
    const { port } = hot;
    runtime.claims = new WorkspaceClaims(this.options.claims, () => this.bareIdsMean(id));
    runtime.sender = new SlackSender(port);
    runtime.inbox = this.inboxOf(id, port, runtime.claims, runtime.sender);
    return runtime;
  }

  private async open(row: SlackCredentialRow, client: Slack, identity: SlackIdentity, confirmed: boolean): Promise<void> {
    await this.options.states.known(identity, row.id, tsOf(new Date(this.now().getTime() - DAY_MS)));
    const reads = row.userToken === null ? noTokenSlack() : client;
    const held = this.runtimes.get(identity.teamId);
    if (held) {
      // The same workspace with another token, or by another credential: its cursors and items stay, the old client is never asked again.
      // Its passes end before the client changes; `apply` starts the loops again, which read at once.
      held.inbox.stop();
      held.inbox.renewed();
      held.hot.swap(reads);
      Object.assign(held, { credential: row, confirmed, name: identity.teamName });
      return;
    }
    this.runtimes.set(identity.teamId, this.runtime(identity.teamId, identity.teamName, row, reads, confirmed));
  }

  /** The rows from before several workspaces go to the workspace that was configured: the one the environment (or the old file) has a token for. */
  private async adopt(row: SlackCredentialRow, taken: Map<string, string>): Promise<void> {
    const team = [...taken].find(([, credential]) => credential === row.id)?.[0];
    const runtime = team ? this.runtimes.get(team) : undefined;
    if (!team || !runtime?.confirmed || this.adopted.has(team)) return;
    const state = await this.options.states.get(team);
    if (!state) return;
    const everything = row.source !== "store";
    const moved = await this.options.states.adopt({ teamId: team, teamName: state.name, url: state.url, userId: state.userId, userName: state.userName }, { everything });
    if (everything) await this.options.settings.importFor(team);
    this.adopted.add(team);
    if (moved > 0) {
      console.log(`slack: ${moved} item(s) from before now belong to ${team}`);
      await Promise.all([this.old.show(), runtime.inbox.show()]);
    }
  }

  /** Starts and stops the loops as the switch, the settings and the credentials say, and shows what each workspace holds. */
  private async apply(): Promise<void> {
    if (this.stopped) return;
    const on = this.enabled;
    for (const runtime of this.runtimes.values()) {
      const { inbox, credential } = runtime;
      inbox.pollEvery = this.options.settings.current().intervalSeconds * 1000;
      const reads = credential?.userToken ?? null;
      const appToken = reads === null ? null : (credential?.appToken ?? null);
      inbox.socketOn = appToken !== null;
      if (runtime.socket && (!on || runtime.socket.appToken !== appToken)) this.close(runtime);
      await inbox.show().catch((error: unknown) => console.warn(`slack: ${runtime.id}: ${messageOf(error)}`));
      if (!on || reads === null) inbox.stop();
      else if (!inbox.running) inbox.start();
      if (on && appToken !== null && !runtime.socket) this.connect(runtime, appToken);
    }
    await this.old.show().catch((error: unknown) => console.warn(`slack: ${messageOf(error)}`));
    this.republish(null);
  }

  private connect(runtime: Runtime, appToken: string): void {
    const socket = this.options.socket({
      workspace: runtime.id,
      appToken,
      openSocket: () => runtime.hot.port.openSocket(appToken),
      onEvent: (event) => {
        if (runtime.socket === mine) runtime.inbox.handleSocketEvent(event);
      },
      onState: (state) => {
        if (runtime.socket === mine) this.socketState(runtime.id, state);
      },
    });
    const mine = { appToken, stop: () => socket.stop() };
    runtime.socket = mine;
    void socket.start().catch((error: unknown) => console.warn(`slack socket: ${runtime.id}: ${messageOf(error)}`));
  }

  private close(runtime: Runtime): void {
    runtime.socket?.stop();
    runtime.socket = null;
    runtime.inbox.setSocketState("disconnected");
  }

  private halt(runtime: Runtime): void {
    if (runtime.socket) this.close(runtime);
    runtime.inbox.stop();
  }

  /** A workspace's socket opened or closed. */
  socketState(workspace: string, state: SocketState): void {
    this.runtimes.get(workspace)?.inbox.setSocketState(state);
  }

  async tick(): Promise<void> {
    if (this.options.settings.importPending) await this.options.settings.importOnce().catch((error: unknown) => console.warn(`slack settings: the old rules were not read: ${messageOf(error)}`));
    if (this.enabled && this.unsure) await this.reconcile();
    await this.digestTick();
  }

  private async digestTick(): Promise<void> {
    const { digest } = this.options.settings.current();
    const runtime = digest ? this.runtimes.get(digest.workspace) : undefined;
    if (!digest || !this.enabled || !runtime?.credential?.userToken) return;
    const now = this.now();
    const [h, m] = digest.at.split(":").map(Number) as [number, number];
    const late = now.getHours() * 60 + now.getMinutes() - (h * 60 + m);
    if (late < 0 || late >= DIGEST_LATE_MIN) return;
    const day = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-${String(now.getDate()).padStart(2, "0")}`;
    // Claimed before it is sent: a restart in between loses a digest, and never sends two.
    if (!(await this.options.states.claimDigest(runtime.id, day))) return;
    await runtime.inbox.postDigest(digest.channel).catch((error: unknown) => console.warn(`slack: ${runtime.id}: digest failed: ${messageOf(error)}`));
  }

  /** Before a person's click that needs a workspace, or a token of it: asks who the credentials are for where nobody said, whatever the switch says. */
  private async knowing(workspace: string | null, token: boolean): Promise<void> {
    if (this.enabled) return;
    // From what the store knows now, which asks nobody: at the start, or just after a credential was entered, nothing is known yet.
    await this.reconcile();
    if (this.enabled || this.pending.size === 0) return;
    const runtime = workspace === null ? undefined : this.runtimes.get(workspace);
    if (!runtime || (token && !runtime.credential)) await this.reconcile(true);
  }

  // ── What the rest of the machine asks ──

  /** How many workspaces a write could mean: a credential that has not said who it is counts. */
  private get configured(): number {
    return Math.max(this.runtimes.size, [...this.runtimes.values()].filter((r) => r.credential).length + this.pending.size);
  }

  /** Whether the bare channel ids of `luna.yaml` mean this workspace's. */
  private bareIdsMean(workspace: string): boolean {
    const named = this.options.settings.current().channelsWorkspace;
    return named !== null ? named === workspace : this.configured === 1;
  }

  /** The repository that claims a channel of this workspace; with none named, of the only one. */
  claimedBy(channel: string, workspace: string | null): string | null {
    const runtime = workspace === null ? this.only() : this.runtimes.get(workspace);
    return runtime?.claims.repoOf(channel) ?? null;
  }

  claimsOf(workspace: string | null): WorkspaceClaims {
    return (workspace === null ? this.only() : this.runtimes.get(workspace))?.claims ?? new WorkspaceClaims(this.options.claims, () => false);
  }

  private only(): Runtime | undefined {
    return this.configured === 1 ? [...this.runtimes.values()][0] : undefined;
  }

  /** The door of one workspace, or of the only one; null where a write may not go. */
  senderFor(workspace: string | null): SlackSender | null {
    const runtime = workspace === null ? this.only() : this.runtimes.get(workspace);
    return runtime?.credential ? runtime.sender : null;
  }

  /** The same, for a caller that must say why not. */
  doorOf(workspace: string | null): SlackSender {
    return this.named(workspace).sender;
  }

  /** The reads of one workspace, or of the only one. */
  portOf(workspace: string | null): Slack {
    return this.named(workspace).hot.port;
  }

  private named(workspace: string | null): Runtime {
    if (workspace !== null) {
      const runtime = this.runtimes.get(workspace);
      if (!runtime) throw new UnknownWorkspaceError(workspace);
      return runtime;
    }
    if (this.configured > 1) throw new WorkspaceRequiredError();
    const runtime = [...this.runtimes.values()][0];
    if (!runtime) throw this.pending.size > 0 ? new WorkspaceUnknownError([...this.pending.values()][0]!) : new NoSlackTokenError();
    return runtime;
  }

  /** Where the bot opens a thread per ticket: the settings' workspace and channel, with that workspace's bot token. */
  bot(): ReturnType<Extract<NonNullable<ThreadRepliesOptions["slack"]>, () => unknown>> {
    const { bot } = this.options.settings.current();
    const token = bot ? this.runtimes.get(bot.workspace)?.credential?.botToken : null;
    return bot && token ? { token, channel: bot.channel, workspace: bot.workspace } : null;
  }

  /** The channel incidents are read from, when its workspace is configured. */
  incidentSource(): { port: Slack; channel: string } | null {
    const { incidents } = this.options.settings.current();
    return incidents && this.runtimes.get(incidents.workspace)?.credential?.userToken ? { port: this.portOf(incidents.workspace), channel: incidents.channel } : null;
  }

  /** Where the status report's summary goes, when its workspace is configured. */
  statusReport(): { workspace: string; channel: string } | null {
    const { statusReport } = this.options.settings.current();
    return statusReport && this.runtimes.get(statusReport.workspace)?.credential?.userToken ? statusReport : null;
  }

  isVip(workspace: string, author: { id: string; name: string }): boolean {
    return vipOf(rulesOf(this.options.settings.current(), workspace), { ...author, isBot: false });
  }

  // ── The snapshot ──

  private status(runtime: Runtime): SlackWorkspace {
    const s = runtime.inbox.snapshot;
    const waiting = runtime.credential === null ? ([...this.pending.values()][0] ?? "waiting for its credential") : null;
    return {
      id: runtime.id, name: runtime.name, credential: runtime.credential?.id ?? "", me: s.me, polledAt: s.polledAt, error: waiting ?? s.error, backoffUntil: runtime.inbox.heldUntil, socket: s.socket, quiet: s.quiet, sla: s.sla,
      scope: s.scope ?? "opted_in", optedIn: s.optedIn ?? 0,
    };
  }

  get snapshot(): SlackSnapshot {
    const runtimes = [...this.runtimes.values()].sort((a, b) => a.name.localeCompare(b.name) || a.id.localeCompare(b.id));
    const settings = this.options.settings.current();
    const base = this.old.snapshot;
    const waiting: SlackWorkspace[] = [...this.pending].map(([credential, error]) => ({ id: null, name: null, credential, me: null, polledAt: null, error, backoffUntil: null, socket: "off", quiet: base.quiet, sla: base.sla, scope: settings.scope, optedIn: 0 }));
    const workspaces = [...runtimes.map((r) => this.status(r)), ...waiting];
    const first = runtimes[0]?.inbox.snapshot ?? base;
    const errors = workspaces.filter((w) => w.error !== null);
    const sockets = new Set(workspaces.map((w) => w.socket).filter((s) => s !== "off"));
    const polled = runtimes.map((r) => r.inbox.snapshot.polledAt).filter((p): p is string => p !== null).sort();
    return {
      items: [...runtimes.flatMap((r) => r.inbox.snapshot.items), ...base.items].sort((a, b) => b.ts.localeCompare(a.ts)),
      watches: [...runtimes.flatMap((r) => r.inbox.snapshot.watches), ...base.watches],
      // The fields of one workspace, for the TUI: the only one's as they were; of several, the first's and the worst.
      me: first.me,
      polledAt: polled[0] ?? null,
      error: errors.length === 0 ? null : workspaces.length === 1 ? errors[0]!.error : errors.map((w) => `${w.name ?? w.credential}: ${w.error}`).join("; "),
      socket: sockets.size === 0 ? "off" : sockets.has("disconnected") ? "disconnected" : "connected",
      sla: first.sla,
      quiet: runtimes.length > 0 ? runtimes.every((r) => r.inbox.snapshot.quiet) : base.quiet,
      scope: runtimes.some((r) => r.inbox.readScope === "all") ? "all" : "opted_in",
      optedIn: runtimes.reduce((sum, r) => sum + (r.inbox.snapshot.optedIn ?? 0), 0),
      workspaces,
    };
  }

  private republish(workspace: string | null): void {
    // An inbox may speak while the hub is being built.
    if (!this.old) return;
    this.options.publish(this.snapshot);
    if (workspace) this.options.changed(workspace);
    else if (workspace === null) for (const id of this.runtimes.keys()) this.options.changed(id);
  }

  // ── The routes ──

  /** Where a request about an item goes: the workspace its id names, or the request names, or the only one. */
  private async target(id: string, workspace?: string, token = false): Promise<{ inbox: SlackInbox; id: string }> {
    const ref = slackRef(id);
    if (!ref) throw new NoItemError(id);
    if (ref.workspace && workspace && ref.workspace !== workspace) throw new WorkspaceMismatchError(id, workspace);
    const named = ref.workspace ?? workspace ?? null;
    const reaction = id.endsWith(":reaction") ? "reaction" : undefined;
    await this.knowing(named, token);
    if (named === null && this.configured === 0) return { inbox: this.old, id };
    const runtime = this.named(named);
    const full = slackItemId(runtime.id, ref.channel, ref.root, reaction);
    // A row from before that this workspace did not take can still be cleared by its old id.
    if (named === null && !(await this.options.allStore.item(full)) && (await this.options.allStore.item(id))) return { inbox: this.old, id };
    return { inbox: runtime.inbox, id: full };
  }

  async pollOnce(force = false, workspace?: string): Promise<SlackSnapshot> {
    const targets = workspace === undefined ? [...this.runtimes.values()] : [this.named(workspace)];
    if (this.enabled) await Promise.allSettled(targets.filter((r) => r.credential?.userToken).map((r) => r.inbox.pollOnce(force)));
    return this.runtimes.size === 0 && this.pending.size === 0 ? { ...this.snapshot, error: new NoSlackTokenError().message } : this.snapshot;
  }

  async patch(id: string, { workspace, ...patch }: SlackItemPatch, tap: Tap): Promise<SlackItem> {
    const to = await this.target(id, workspace);
    return to.inbox.patch(to.id, patch, tap);
  }

  async relate(id: string, { workspace, ...input }: SlackRelationInput): Promise<SlackItem> {
    const to = await this.target(id, workspace);
    return to.inbox.relate(to.id, input);
  }

  async reply(id: string, text: string, tap: Tap, nudge = false, seen?: { id: string; hash: string }, workspace?: string): Promise<SlackItem> {
    const to = await this.target(id, workspace, true);
    return to.inbox.reply(to.id, text, tap, nudge, seen);
  }

  async toTask(id: string, { workspace, ...input }: SlackTaskInput, tap: Tap): Promise<TaskRow> {
    const to = await this.target(id, workspace);
    return to.inbox.toTask(to.id, input, tap);
  }

  async undo(id: string, workspace?: string): Promise<SlackItem> {
    const to = await this.target(id, workspace);
    return to.inbox.undo(to.id);
  }

  async thread(id: string, workspace?: string): Promise<SlackThread> {
    const to = await this.target(id, workspace, true);
    return to.inbox.thread(to.id);
  }

  async watches(workspace?: string): Promise<SlackWatch[]> {
    if (workspace !== undefined) return this.named(workspace).inbox.watches();
    return (await Promise.all([...this.runtimes.values()].map((r) => r.inbox.watches()))).flat();
  }

  async addWatch({ workspace, ...input }: SlackWatchInput): Promise<SlackWatch> {
    await this.knowing(workspace ?? null, false);
    return this.named(workspace ?? null).inbox.addWatch(input);
  }

  private async ownerOf(watch: string): Promise<SlackInbox> {
    const found = (await this.options.allStore.watches()).find((w) => w.id === watch);
    if (!found) throw new NoWatchError(watch);
    return (found.workspace ? this.runtimes.get(found.workspace)?.inbox : this.old) ?? Promise.reject(new UnknownWorkspaceError(found.workspace ?? ""));
  }

  async patchWatch(id: string, patch: SlackWatchPatch): Promise<SlackWatch> {
    return (await this.ownerOf(id)).patchWatch(id, patch);
  }

  async deleteWatch(id: string): Promise<void> {
    return (await this.ownerOf(id)).deleteWatch(id);
  }

  async metrics(since: Date, workspace?: string): Promise<SlackMetrics> {
    if (workspace !== undefined) return this.named(workspace).inbox.metrics(since);
    const groups = await Promise.all([...[...this.runtimes.values()].map((r) => r.inbox), this.old].map((inbox) => inbox.metricGroup(since)));
    return slackMetrics(since, groups, this.snapshot.sla);
  }

  triageRuns(since: Date): Promise<SlackTriageRuns> {
    return this.old.triageRuns(since);
  }

  async digest(): Promise<string> {
    const { digest } = this.options.settings.current();
    return this.named(digest?.workspace ?? null).inbox.digest();
  }

  async usergroups(workspace?: string): Promise<Usergroup[]> {
    return this.listing(workspace, (inbox) => inbox.usergroups());
  }

  async channels(workspace?: string): Promise<ChannelInfo[]> {
    return this.listing(workspace, (inbox) => inbox.channels());
  }

  /** One workspace's listing, or every workspace's: there, one that fails leaves the rest. With none configured it says so. */
  private async listing<T extends object>(workspace: string | undefined, read: (inbox: SlackInbox) => Promise<T[]>): Promise<Array<T & { workspace: string }>> {
    await this.knowing(workspace ?? null, true);
    if (workspace !== undefined || this.configured <= 1) {
      const runtime = this.named(workspace ?? null);
      return (await read(runtime.inbox)).map((entry) => ({ ...entry, workspace: runtime.id }));
    }
    const all = await Promise.allSettled([...this.runtimes.values()].map(async (r) => (await read(r.inbox)).map((entry) => ({ ...entry, workspace: r.id }))));
    return all.flatMap((r) => (r.status === "fulfilled" ? r.value : []));
  }
}
