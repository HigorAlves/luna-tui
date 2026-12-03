// Several workspaces at once, each with its own client, socket, cursor, backoff and error. No database and no network.
import { FACTORY_DEFAULTS, type SlackSnapshot } from "@hardness/contracts";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { SlackItemRow } from "@hardness/domain/slack";
import { MemorySlackSettings, MemorySlackStore, MemorySlackWorkspaces, type FakeSlack, fakeSlack } from "@hardness/testing/slack";
import { ChannelClaims } from "../channel-claims.ts";
import { type SlackCredentialRow, type SlackCredentials, SlackHub, UnknownWorkspaceError, WorkspaceMismatchError, WorkspaceRequiredError } from "../slack-hub.ts";
import { NoItemError } from "../slack-inbox.ts";
import { SlackSettingsReader } from "../slack-settings.ts";
import { tapOf } from "../slack-send.ts";
import { NoSlackTokenError, type RawMessage } from "../slack.ts";

const T0 = new Date("2026-11-02T12:00:00Z").getTime();
const HOUR = 3_600_000;
const tsAt = (ms: number): string => (ms / 1000).toFixed(6);
const TAP = tapOf("test");
const ROOT = tsAt(T0 - HOUR);
afterEach(() => {
  vi.restoreAllMocks();
  vi.useRealTimers();
});

interface Team {
  team: string;
  user?: string;
  messages?: RawMessage[];
  fail?: string | null;
}
const message = (text: string, at = T0 - HOUR): RawMessage => ({ ts: tsAt(at), user: "U2", botId: null, text, subtype: null, threadTs: null, replyCount: 0, latestReply: null });

async function world(options: { credentials?: SlackCredentialRow[]; teams?: Record<string, Team>; store?: MemorySlackStore; states?: MemorySlackWorkspaces; settings?: MemorySlackSettings; legacy?: boolean; claimed?: string[]; watch?: boolean } = {}) {
  const clock = { ms: T0 };
  const teams: Record<string, Team> = options.teams ?? { "xoxp-one": { team: "T1", messages: [message("from one")] }, "xoxp-two": { team: "T2", messages: [message("from two")] } };
  const clients = new Map<string, FakeSlack>();
  const client = (token: string) => {
    const found = clients.get(token);
    if (found) return found;
    const t = () => teams[token]!;
    const guard = () => {
      if (t().fail) throw new Error(t().fail!);
    };
    const slack = fakeSlack({
      me: async () => (guard(), { id: t().user ?? "U1", name: `me-${t().team}`, team: { id: t().team, name: `Name ${t().team}`, url: `https://${t().team.toLowerCase()}.slack.com/` } }),
      conversations: async () => (guard(), [{ id: "C1", name: "eng", kind: "channel" as const }]),
      history: async (_c, oldest) => (guard(), (t().messages ?? []).filter((m) => Number(m.ts) > Number(oldest))),
      replies: async () => [],
      usergroups: async () => [{ id: "S1", handle: `h-${t().team}`, name: "x" }],
      userInfo: async (id) => ({ id, name: "marta", isBot: false }),
      channelInfo: async (id) => ({ id, name: "eng", kind: "channel" as const }),
      permalink: async () => "",
      postMessage: async () => (guard(), "9.9"),
      mark: async () => {},
      openDm: async () => "D1",
      openSocket: async (app) => `wss://${app}`,
    });
    clients.set(token, slack);
    return slack;
  };
  const rows = { value: options.credentials ?? [credential("c1", "xoxp-one", "xapp-one"), credential("c2", "xoxp-two", "xapp-two")] };
  const reports: Array<[string, unknown]> = [];
  const listeners = new Set<() => void>();
  const credentials: SlackCredentials = { list: async () => rows.value, onChange: (l) => (listeners.add(l), () => listeners.delete(l)), report: async (id, r) => void reports.push([id, r]) };
  const all = options.store ?? new MemorySlackStore();
  const states = options.states ?? new MemorySlackWorkspaces();
  const port = options.settings ?? new MemorySlackSettings();
  const settings = new SlackSettingsReader({ port, workspaces: states, files: { read: async () => null }, ...(options.legacy ? { legacy: { rulesPath: "/r.md", digestAt: { hour: 8, minute: 0 } } } : {}) });
  await settings.importOnce();
  const sockets: Array<{ url: string; state: string; app: string; emit: (e: unknown) => void }> = [];
  const published: SlackSnapshot[] = [];
  const changed: string[] = [];
  const claims = new ChannelClaims(async () => ["/r/a"], async () => ({ conversation: { ...FACTORY_DEFAULTS.conversation, channels: options.claimed ?? [] }, scoring: FACTORY_DEFAULTS.scoring }));
  const hub = new SlackHub({
    credentials, settings, states, claims,
    storeFor: (workspace) => new MemorySlackStore(workspace, all),
    allStore: all,
    client,
    socket: ({ appToken, onEvent, onState }) => {
      const s = { url: "", state: "new", app: appToken, emit: onEvent as (e: unknown) => void };
      sockets.push(s);
      return { start: async () => void ((s.state = "open"), onState("connected")), stop: () => void (s.state = "closed") };
    },
    inbox: () => ({ triager: null, findTask: async () => null, linkPr: () => null, createTask: async () => ({ id: "task" }) as never }),
    publish: (s) => void published.push(s),
    changed: (w) => void changed.push(w),
    now: () => new Date(clock.ms),
  });
  if (options.watch !== false) for (const team of ["T1", "T2"]) await new MemorySlackStore(team, all).addWatch({ kind: "channel", value: "C1", label: "#eng", channels: [], priority: null });
  await hub.reconcile();
  return { hub, teams, clients, client, rows, reports, all, states, port, settings, sockets, published, changed, clock, notify: async () => { for (const l of listeners) l(); await hub.reconcile(); }, posts: (token: string) => clients.get(token)?.calls.filter((c) => c[0] === "postMessage").map((c) => c.slice(1)) ?? [] };
}
const credential = (id: string, userToken: string | null, appToken: string | null = null, over: Partial<SlackCredentialRow> = {}): SlackCredentialRow => ({ id, source: "store", userToken, appToken, botToken: null, identity: null, ...over });
const quiet = () => vi.spyOn(console, "warn").mockImplementation(() => {});

describe("two workspaces", () => {
  it("are read side by side, each item naming its own, with the same channel id in both", async () => {
    const w = await world();
    const snapshot = await w.hub.pollOnce(true);
    expect(snapshot.items.map((i) => [i.id, i.workspace, i.text]).sort()).toEqual([[`T1:C1:${ROOT}`, "T1", "from one"], [`T2:C1:${ROOT}`, "T2", "from two"]]);
    expect(snapshot.workspaces?.map((x) => [x.id, x.name, x.credential, x.error, x.me?.name])).toEqual([["T1", "Name T1", "c1", null, "me-T1"], ["T2", "Name T2", "c2", null, "me-T2"]]);
    w.hub.stop();
  });

  it("one that fails keeps its items as last read, with its own error and backoff, and the other goes on", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    quiet();
    w.teams["xoxp-one"]!.fail = "Slack rate limit on conversations.history: retry after 60s";
    w.teams["xoxp-two"]!.messages!.push(message("more from two", T0 - 1000));
    const snapshot = await w.hub.pollOnce(true);
    expect(snapshot.items.map((i) => i.text).sort()).toEqual(["from one", "from two", "more from two"]);
    const [one, two] = snapshot.workspaces!;
    expect([one!.error, one!.backoffUntil !== null]).toEqual([expect.stringMatching(/rate limit/i), true]);
    expect([two!.error, two!.backoffUntil]).toEqual([null, null]);
    expect(snapshot.error).toMatch(/Name T1/);
    w.hub.stop();
  });

  it("the one that failed for hours catches up from its own cursor after a restart, with the other far ahead", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    quiet();
    w.teams["xoxp-one"]!.fail = "fetch failed";
    for (let h = 1; h <= 30; h++) {
      w.teams["xoxp-one"]!.messages!.push(message(`one ${h}`, T0 + h * HOUR));
      w.teams["xoxp-two"]!.messages!.push(message(`two ${h}`, T0 + h * HOUR));
    }
    w.clock.ms = T0 + 30 * HOUR + 1000;
    await w.hub.pollOnce(true);
    w.hub.stop();
    w.teams["xoxp-one"]!.fail = null;
    const again = await world({ store: w.all, states: w.states, teams: w.teams, watch: false });
    again.clock.ms = T0 + 31 * HOUR;
    await again.hub.pollOnce(true);
    const texts = [...w.all.rows.values()].map((r) => r.text);
    expect(texts.filter((t) => t.startsWith("one ")).length).toBe(30);
    expect(texts.filter((t) => t.startsWith("two ")).length).toBe(30);
    again.hub.stop();
  });

  it("tells who changed, and only that one", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    w.changed.length = 0;
    await w.hub.patch(`T2:C1:${ROOT}`, { seen: true }, TAP);
    expect([...new Set(w.changed)]).toEqual(["T2"]);
    w.hub.stop();
  });

  it("the old single fields are the only workspace's, as they were", async () => {
    const w = await world({ credentials: [credential("c1", "xoxp-one")] });
    const snapshot = await w.hub.pollOnce(true);
    expect([snapshot.me?.id, snapshot.error, snapshot.socket, snapshot.polledAt]).toEqual(["U1", null, "off", new Date(T0).toISOString()]);
    w.hub.stop();
  });
});

describe("a write", () => {
  it("goes to the workspace its id names, with that one's token and no other's", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    await w.hub.reply(`T2:C1:${ROOT}`, "on it", TAP);
    expect([w.posts("xoxp-one"), w.posts("xoxp-two")]).toEqual([[], [["C1", "on it", ROOT]]]);
    w.hub.stop();
  });

  it("takes an old id with the workspace named beside it", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    await w.hub.reply(`C1:${ROOT}`, "on it", TAP, true, undefined, "T1");
    expect(w.posts("xoxp-one")).toEqual([["C1", "<@U2> on it", ROOT]]);
    w.hub.stop();
  });

  it("is refused, and sends nothing, when the workspace is missing, unknown or not the id's", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    await expect(w.hub.reply(`C1:${ROOT}`, "x", TAP)).rejects.toThrow(WorkspaceRequiredError);
    await expect(w.hub.patch(`C1:${ROOT}`, { done: true }, TAP)).rejects.toThrow(WorkspaceRequiredError);
    await expect(w.hub.toTask(`C1:${ROOT}`, {}, TAP)).rejects.toThrow(WorkspaceRequiredError);
    await expect(w.hub.relate(`C1:${ROOT}`, { relation: "none" })).rejects.toThrow(WorkspaceRequiredError);
    await expect(w.hub.undo(`C1:${ROOT}`)).rejects.toThrow(WorkspaceRequiredError);
    await expect(w.hub.addWatch({ kind: "keyword", value: "x", channels: [], priority: null })).rejects.toThrow(WorkspaceRequiredError);
    await expect(w.hub.reply(`T9:C1:${ROOT}`, "x", TAP)).rejects.toThrow(UnknownWorkspaceError);
    await expect(w.hub.reply(`T1:C1:${ROOT}`, "x", TAP, false, undefined, "T2")).rejects.toThrow(WorkspaceMismatchError);
    await expect(w.hub.reply("odd", "x", TAP)).rejects.toThrow();
    expect([...w.posts("xoxp-one"), ...w.posts("xoxp-two")]).toEqual([]);
    w.hub.stop();
  });

  it("in the old form goes to the only one configured", async () => {
    const w = await world({ credentials: [credential("c1", "xoxp-one")] });
    await w.hub.pollOnce(true);
    await w.hub.reply(`C1:${ROOT}`, "on it", TAP);
    expect(w.posts("xoxp-one")).toEqual([["C1", "on it", ROOT]]);
    await expect(w.hub.reply("C1:1.0", "x", TAP)).rejects.toThrow(NoItemError);
    w.hub.stop();
  });

  it("in the old form is refused while a second credential has not said who it is yet", async () => {
    quiet();
    const w = await world({ teams: { "xoxp-one": { team: "T1", messages: [message("from one")] }, "xoxp-two": { team: "T2", fail: "fetch failed" } } });
    await w.hub.pollOnce(true);
    await expect(w.hub.reply(`C1:${ROOT}`, "x", TAP)).rejects.toThrow(WorkspaceRequiredError);
    expect(w.hub.snapshot.workspaces?.map((x) => [x.id, x.credential, x.error])).toEqual([["T1", "c1", null], [null, "c2", "fetch failed"]]);
    w.hub.stop();
  });

  it("with nothing configured says there is no token", async () => {
    const w = await world({ credentials: [] });
    await w.all.save([{ ...(await storedRow()), id: `C1:${ROOT}` }]);
    await expect(w.hub.reply(`C1:${ROOT}`, "x", TAP)).rejects.toThrow(NoSlackTokenError);
    await expect(w.hub.reply("C1:1.0", "x", TAP)).rejects.toThrow(NoItemError);
    expect((await w.hub.pollOnce(true)).error).toMatch(/no Slack user token/);
    w.hub.stop();
  });

  it("the door of a workspace that is not named opens only where there is one", async () => {
    const w = await world();
    expect(w.hub.senderFor(null)).toBeNull();
    expect(w.hub.senderFor("T9")).toBeNull();
    expect(w.hub.senderFor("T1")).not.toBeNull();
    expect(() => w.hub.doorOf(null)).toThrow(WorkspaceRequiredError);
    expect(() => w.hub.doorOf("T9")).toThrow(UnknownWorkspaceError);
    w.hub.stop();
  });
});

const storedRow = async (over: Partial<SlackItemRow> = {}): Promise<SlackItemRow> => ({
  id: `T1:C1:${ROOT}`, kind: "mention", channel: { id: "C1", name: "eng", kind: "channel" }, author: { id: "U2", name: "marta", isBot: false }, text: "stored", threadTs: null, context: [], permalink: "", ts: new Date(T0 - HOUR).toISOString(), slackTs: ROOT, matched: [], count: 1, replies: 0,
  youReplied: false, seenAt: null, doneAt: null, snoozedUntil: null, reopenedAt: null, triage: null, linked: { pr: null, taskId: null }, arrivedAt: new Date(T0).toISOString(), repliedAt: null, ...over,
});

describe("the switch", () => {
  it("off: no poll, no socket and no digest; a person's reply still goes", async () => {
    const settings = new MemorySlackSettings({ digest: { workspace: "T1", at: "00:00" } });
    settings.enabled = false;
    const w = await world({ settings });
    expect(w.sockets).toEqual([]);
    await w.hub.pollOnce(true);
    expect(w.clients.get("xoxp-one")!.history).not.toHaveBeenCalled();
    await w.hub.tick();
    expect([...w.posts("xoxp-one"), ...w.posts("xoxp-two")]).toEqual([]);
    await new MemorySlackStore("T1", w.all).save([await storedRow()]);
    await w.hub.reply(`T1:C1:${ROOT}`, "by hand", TAP);
    expect(w.posts("xoxp-one")).toEqual([["C1", "by hand", ROOT]]);
    expect(w.hub.enabled).toBe(false);
    w.hub.stop();
  });

  it("on and off again starts and stops every loop", async () => {
    const settings = new MemorySlackSettings();
    settings.enabled = false;
    const w = await world({ settings });
    await settings.enable(true);
    await vi.waitFor(() => expect(w.sockets.map((s) => s.state)).toEqual(["open", "open"]));
    await vi.waitFor(() => expect(w.clients.get("xoxp-two")!.history).toHaveBeenCalled());
    await settings.enable(false);
    await vi.waitFor(() => expect(w.sockets.map((s) => s.state)).toEqual(["closed", "closed"]));
    expect(w.hub.snapshot.workspaces?.map((x) => x.socket)).toEqual(["disconnected", "disconnected"]);
    w.hub.stop();
  });
});

describe("sockets", () => {
  it("are one per workspace: a new app token restarts that one alone", async () => {
    const w = await world();
    expect(w.sockets.map((s) => [s.app, s.state])).toEqual([["xapp-one", "open"], ["xapp-two", "open"]]);
    w.rows.value = [credential("c1", "xoxp-one", "xapp-new"), w.rows.value[1]!];
    await w.notify();
    expect(w.sockets.map((s) => [s.app, s.state])).toEqual([["xapp-one", "closed"], ["xapp-two", "open"], ["xapp-new", "open"]]);
    w.hub.stop();
    expect(w.sockets.map((s) => s.state)).toEqual(["closed", "closed", "closed"]);
  });

  it("one that closes shows on its own workspace", async () => {
    const w = await world();
    expect(w.hub.snapshot.workspaces?.map((x) => x.socket)).toEqual(["connected", "connected"]);
    w.hub.socketState("T2", "disconnected");
    await vi.waitFor(() => expect(w.hub.snapshot.workspaces?.map((x) => x.socket)).toEqual(["connected", "disconnected"]));
    expect(w.hub.snapshot.socket).toBe("disconnected");
    w.hub.stop();
  });

  it("an event of one workspace never marks a channel of another", async () => {
    vi.useFakeTimers({ now: T0, toFake: ["setTimeout", "clearTimeout"] });
    const w = await world();
    await w.hub.pollOnce(true);
    const before = w.clients.get("xoxp-two")!.history.mock.calls.length;
    w.sockets[0]!.emit({ type: "message", channel: "C1", ts: ROOT, text: "x" });
    await vi.advanceTimersByTimeAsync(3_500);
    expect(w.clients.get("xoxp-two")!.history.mock.calls.length).toBe(before);
    w.hub.stop();
  });
});

describe("credentials that change", () => {
  it("a new token of the same workspace is used at once, and the cursor stays", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    const cursor = (await w.states.get("T1"))!.channels;
    w.teams["xoxp-next"] = { team: "T1", messages: w.teams["xoxp-one"]!.messages };
    w.rows.value = [credential("c1", "xoxp-next", "xapp-one"), w.rows.value[1]!];
    await w.notify();
    await w.hub.reply(`T1:C1:${ROOT}`, "hi", TAP);
    expect([w.posts("xoxp-one"), w.posts("xoxp-next")]).toEqual([[], [["C1", "hi", ROOT]]]);
    expect((await w.states.get("T1"))!.channels).toEqual(cursor);
    w.hub.stop();
  });

  it("a token of another workspace under the same credential is another workspace: the old one's items are never answered with it", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    w.teams["xoxp-three"] = { team: "T3", messages: [] };
    w.rows.value = [credential("c1", "xoxp-three"), w.rows.value[1]!];
    await w.notify();
    await expect(w.hub.reply(`T1:C1:${ROOT}`, "x", TAP)).rejects.toThrow(UnknownWorkspaceError);
    expect(w.posts("xoxp-three")).toEqual([]);
    expect((await w.states.get("T1"))!.removedAt).not.toBeNull();
    expect(w.hub.snapshot.workspaces?.map((x) => x.id).sort()).toEqual(["T2", "T3"]);
    w.hub.stop();
  });

  it("a workspace whose credential is gone stops, leaves the snapshot, and comes back with its items", async () => {
    const w = await world();
    await w.hub.pollOnce(true);
    const [one, two] = w.rows.value;
    w.rows.value = [two!];
    await w.notify();
    expect(w.hub.snapshot.items.map((i) => i.workspace)).toEqual(["T2"]);
    expect(w.sockets[0]!.state).toBe("closed");
    expect((await w.states.get("T1"))!.removedAt?.getTime()).toBe(T0);
    w.rows.value = [one!, two!];
    await w.notify();
    expect(w.hub.snapshot.items.map((i) => i.workspace).sort()).toEqual(["T1", "T2"]);
    expect((await w.states.get("T1"))!.removedAt).toBeNull();
    w.hub.stop();
  });

  it("after a restart with Slack down, the known workspace shows its items with the error and is not taken for removed", async () => {
    const first = await world();
    await first.hub.pollOnce(true);
    first.hub.stop();
    quiet();
    const teams: Record<string, Team> = { ...first.teams, "xoxp-one": { ...first.teams["xoxp-one"]!, fail: "fetch failed" } };
    const w = await world({ store: first.all, states: first.states, teams, watch: false });
    expect((await w.states.get("T1"))!.removedAt).toBeNull();
    expect(w.hub.snapshot.items.map((i) => i.workspace).sort()).toEqual(["T1", "T2"]);
    expect(w.hub.snapshot.error).toMatch(/fetch failed/);
    teams["xoxp-one"]!.fail = null;
    await w.hub.tick();
    expect(w.hub.snapshot.workspaces?.map((x) => [x.id, x.error])).toEqual([["T1", null], ["T2", null]]);
    w.hub.stop();
  });

  it("an identity the store already has is enough to read on while `auth.test` fails", async () => {
    quiet();
    const w = await world({ credentials: [credential("c1", "xoxp-one", null, { identity: { teamId: "T1", teamName: "Acme", url: null, userId: "U1", userName: "h" } })], teams: { "xoxp-one": { team: "T1", fail: "fetch failed", messages: [] } } });
    expect(w.hub.snapshot.workspaces?.map((x) => x.id)).toEqual(["T1"]);
    w.hub.stop();
  });

  it("two credentials of one workspace: the first reads it, the second is told", async () => {
    const w = await world({ teams: { "xoxp-one": { team: "T1", messages: [] }, "xoxp-two": { team: "T1", messages: [] } } });
    expect(w.hub.snapshot.workspaces?.map((x) => [x.id, x.credential])).toEqual([["T1", "c1"]]);
    expect(w.reports).toContainEqual(["c2", { problem: "identity_taken" }]);
    expect(w.reports).toContainEqual(["c1", { identity: expect.objectContaining({ teamId: "T1", userId: "U1" }) }]);
    w.hub.stop();
  });

  it("a list that cannot be read leaves every workspace as it is", async () => {
    const w = await world();
    quiet();
    vi.spyOn(w.rows, "value", "get").mockImplementation(() => { throw new Error("disk"); });
    await w.hub.reconcile();
    expect(w.hub.snapshot.workspaces?.length).toBe(2);
    w.hub.stop();
  });

  it("no token ever reaches the snapshot or the log", async () => {
    const log = [vi.spyOn(console, "warn").mockImplementation(() => {}), vi.spyOn(console, "log").mockImplementation(() => {})];
    const w = await world();
    w.teams["xoxp-one"]!.fail = "invalid_auth";
    await w.hub.pollOnce(true);
    const said = JSON.stringify([w.hub.snapshot, w.published, ...log.flatMap((l) => l.mock.calls)]);
    expect(said).not.toMatch(/xoxp|xapp/);
    w.hub.stop();
  });
});

describe("rows from before several workspaces", () => {
  it("go to the one that was configured, with the sends of the environment; a stored credential takes only what is its own", async () => {
    const w = await world({ legacy: true, credentials: [credential("env-slack", "xoxp-one", null, { source: "env" }), credential("c2", "xoxp-two")] });
    expect(w.states.adoptions).toEqual([{ team: "T1", everything: true }, { team: "T2", everything: false }]);
    expect(w.settings.current()).toMatchObject({ digest: { workspace: "T1", at: "08:00" }, imported: { workspace: "T1" } });
    await w.hub.reconcile();
    expect(w.states.adoptions.length).toBe(2);
    w.hub.stop();
  });

  it("are shown while nobody has taken them", async () => {
    const all = new MemorySlackStore();
    await all.save([await storedRow({ id: `C1:${ROOT}` })]);
    quiet();
    const w = await world({ store: all, credentials: [credential("env-slack", "xoxp-one", null, { source: "env" })], teams: { "xoxp-one": { team: "T1", fail: "fetch failed" } } });
    expect(w.hub.snapshot.items.map((i) => [i.id, i.workspace ?? null])).toEqual([[`C1:${ROOT}`, null]]);
    w.hub.stop();
  });
});

describe("the digest", () => {
  const settings = () => new MemorySlackSettings({ digest: { workspace: "T2", channel: null, at: "09:30" } });
  const at = (h: number, m: number) => new Date(2026, 10, 3, h, m).getTime();
  it("goes once a day, at its time, to the workspace it names and about that one alone", async () => {
    const w = await world({ settings: settings() });
    await w.hub.pollOnce(true);
    w.clock.ms = at(9, 29);
    await w.hub.tick();
    expect(w.posts("xoxp-two")).toEqual([]);
    w.clock.ms = at(9, 31);
    await w.hub.tick();
    await w.hub.tick();
    expect(w.posts("xoxp-two").map((p) => p[0])).toEqual(["D1"]);
    expect(String(w.posts("xoxp-two")[0]![1])).not.toContain("from one");
    expect(w.posts("xoxp-one")).toEqual([]);
    w.hub.stop();
  });
  it("is not sent hours late when it is set in the afternoon", async () => {
    const w = await world({ settings: settings() });
    w.clock.ms = at(15, 0);
    await w.hub.tick();
    expect(w.posts("xoxp-two")).toEqual([]);
    w.hub.stop();
  });
});

describe("watches, listings and figures", () => {
  it("a watch is one workspace's, and is found by its id", async () => {
    const w = await world();
    const added = await w.hub.addWatch({ workspace: "T2", kind: "keyword", value: "luna", channels: [], priority: null });
    expect(added.workspace).toBe("T2");
    expect((await w.hub.patchWatch(added.id, { enabled: false })).enabled).toBe(false);
    expect((await w.hub.watches("T1")).some((x) => x.value === "luna")).toBe(false);
    expect((await w.hub.watches()).filter((x) => x.value === "here").map((x) => x.workspace).sort()).toEqual(["T1", "T2"]);
    await w.hub.deleteWatch(added.id);
    expect((await w.hub.watches("T2")).some((x) => x.value === "luna")).toBe(false);
    w.hub.stop();
  });
  it("the listings are of every workspace, each entry naming its own, and one that fails leaves the rest", async () => {
    const w = await world();
    expect((await w.hub.channels()).map((c) => [c.id, c.workspace])).toEqual([["C1", "T1"], ["C1", "T2"]]);
    w.clients.get("xoxp-one")!.usergroups.mockRejectedValue(new Error("x"));
    expect((await w.hub.usergroups()).map((g) => [g.handle, g.workspace])).toEqual([["h-T2", "T2"]]);
    expect((await w.hub.usergroups("T2")).map((g) => g.handle)).toEqual(["h-T2"]);
    w.hub.stop();
  });
  it("the metrics add the workspaces up, each against its own reply clocks", async () => {
    const settings = new MemorySlackSettings({ workspaces: { T1: { replyClocks: { P1: 60 } }, T2: { replyClocks: { P1: 7200 } } } });
    const w = await world({ settings });
    const triage = { priority: "P1" as const, category: "question" as const, expectsReply: true, summary: "", why: "", draft: null, refs: [], deadline: null, by: "model" as const, triagedAt: "", overridden: false };
    for (const team of ["T1", "T2"]) await new MemorySlackStore(team, w.all).save([await storedRow({ id: `${team}:C1:${ROOT}`, triage, repliedAt: new Date(T0 - HOUR + 600_000).toISOString() })]);
    const all = await w.hub.metrics(new Date(0));
    expect([all.replied.P1, all.withinSla.P1]).toEqual([2, 1]);
    expect((await w.hub.metrics(new Date(0), "T2")).withinSla.P1).toBe(1);
    w.hub.stop();
  });
});

describe("a repository's claim on a channel", () => {
  it("counts with one workspace, in none of several until the settings say whose the ids are", async () => {
    const one = await world({ claimed: ["C1"], credentials: [credential("c1", "xoxp-one")], watch: false });
    await one.hub.pollOnce(true);
    expect([one.hub.claimedBy("C1", "T1"), one.all.rows.size]).toEqual(["/r/a", 1]);
    one.hub.stop();
    const several = await world({ claimed: ["C1"], watch: false });
    await several.hub.pollOnce(true);
    expect([several.hub.claimedBy("C1", "T1"), several.all.rows.size]).toEqual([null, 0]);
    await several.port.patch({ channelsWorkspace: "T2" });
    await several.hub.pollOnce(true);
    expect([several.hub.claimedBy("C1", "T1"), several.hub.claimedBy("C1", "T2")]).toEqual([null, "/r/a"]);
    expect([...several.all.rows.values()].map((r) => r.workspace)).toEqual(["T2"]);
    several.hub.stop();
  });
});

describe("a credential whose first call hangs", () => {
  it("does not hold the others' first call", async () => {
    const teams: Record<string, Team> = { "xoxp-one": { team: "T1", messages: [] }, "xoxp-two": { team: "T2", messages: [] } };
    const w = await world({ credentials: [], teams });
    let give: () => void = () => {};
    w.client("xoxp-one").me.mockImplementation(() => new Promise((_resolve, reject) => (give = () => reject(new Error("timed out")))));
    quiet();
    w.rows.value = [credential("c1", "xoxp-one"), credential("c2", "xoxp-two")];
    const done = w.hub.reconcile();
    await vi.waitFor(() => expect(w.client("xoxp-two").me).toHaveBeenCalled());
    give();
    await done;
    expect(w.hub.snapshot.workspaces?.map((x) => x.id)).toEqual(["T2", null]);
    w.hub.stop();
  });
});
