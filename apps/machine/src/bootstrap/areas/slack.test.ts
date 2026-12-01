// The Slack area as one piece over fakes: what it starts, what it stops, and what the environment alone configures.
import { mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { FACTORY_DEFAULTS } from "@hardness/contracts";
import { afterEach, describe, expect, it, vi } from "vitest";

import { ChannelClaims } from "../../application/channel-claims.ts";
import { DecisionLog } from "../../application/decision-log.ts";
import { MemorySlackSettings, MemorySlackStore, MemorySlackWorkspaces, fakeSlack } from "../../test/slack.ts";
import { envSlackCredentials, slackArea } from "./slack.ts";

afterEach(() => vi.restoreAllMocks());

async function area(over: { enabled?: boolean; userToken?: string | null; botToken?: string | null } = {}) {
  vi.spyOn(console, "log").mockImplementation(() => {});
  const settings = new MemorySlackSettings();
  settings.enabled = over.enabled ?? true;
  const all = new MemorySlackStore();
  const slack = fakeSlack({ me: async () => ({ id: "U1", name: "higor", team: { id: "T1", name: "Acme", url: "https://acme.slack.com/" } }), conversations: async () => [], usergroups: async () => [], postMessage: async () => "1.0" });
  const tokens: string[] = [];
  const retention = { due: vi.fn(async () => []), kept: async () => [], clearDrafts: async () => 0, clearCards: async () => 0, deleteItems: async () => 0, pruneRuns: async () => 0, endedCards: async () => [], clearCard: async () => {}, markCard: async () => {} };
  const stateDir = await mkdtemp(join(tmpdir(), "slack-area-"));
  const built = slackArea({
    stores: { all, of: (w) => new MemorySlackStore(w, all), workspaces: new MemorySlackWorkspaces(), retention },
    stateDir,
    decisions: new DecisionLog({ stateDir }),
    claims: new ChannelClaims(async () => [], async () => ({ conversation: FACTORY_DEFAULTS.conversation, scoring: FACTORY_DEFAULTS.scoring })),
    credentials: envSlackCredentials({ userToken: over.userToken === undefined ? "xoxp-1" : over.userToken, appToken: null, botToken: over.botToken ?? null }),
    settings,
    legacy: { rulesPath: join(stateDir, "slack-triage.md"), botChannel: "C7" },
    client: (token) => (tokens.push(token), slack),
    inbox: () => ({ triager: null, findTask: async () => null, linkPr: () => null, createTask: async () => ({}) as never }),
    publish: () => {},
    changed: () => {},
  });
  return { ...built, settingsPort: settings, slack, tokens, retention };
}

describe("the Slack area", () => {
  it("starts the loops of the one the environment configures, as one workspace", async () => {
    const a = await area();
    await a.loops.start();
    expect(a.hub.snapshot.workspaces?.map((w) => [w.id, w.credential])).toEqual([["T1", "env-slack"]]);
    await vi.waitFor(() => expect(a.hub.snapshot.workspaces![0]!.polledAt).not.toBeNull());
    expect(a.retention.due).toHaveBeenCalled();
    expect(a.settings.current().bot).toEqual({ workspace: "T1", channel: "C7" });
    a.loops.stop();
  });

  it("clears old text with the area off, and polls nothing", async () => {
    const a = await area({ enabled: false });
    await a.loops.start();
    await vi.waitFor(() => expect(a.retention.due).toHaveBeenCalled());
    expect(a.slack.conversations).not.toHaveBeenCalled();
    expect(a.hub.snapshot.workspaces?.length).toBe(1);
    a.loops.stop();
  });

  it("with a bot token alone knows the workspace and reads nothing", async () => {
    const a = await area({ userToken: null, botToken: "xoxb-1" });
    await a.loops.start();
    expect(a.tokens).toEqual(["xoxb-1"]);
    expect(a.hub.bot()).toEqual({ token: "xoxb-1", channel: "C7", workspace: "T1" });
    expect(a.slack.conversations).not.toHaveBeenCalled();
    a.loops.stop();
  });

  it("with nothing configured is there and says so", async () => {
    const a = await area({ userToken: null });
    await a.loops.start();
    expect((await a.hub.pollOnce(true)).error).toMatch(/no Slack user token/);
    a.loops.stop();
  });
});
