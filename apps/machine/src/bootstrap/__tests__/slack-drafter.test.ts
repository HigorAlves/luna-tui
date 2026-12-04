// What the bootstrap hands conversation_reply about a card (MX-002): the board column, never a raw task state, and the backlog rank as an ordinal.
// The hub, the stores and the drafter are stubbed: the test reads the drafter's `card` and `rank` as buildSlack wires them.
import { describe, expect, it, vi } from "vitest";

import type { Machine } from "../machine.ts";

const seen = vi.hoisted(() => ({ drafter: null as null | Record<string, (...args: never[]) => unknown>, area: null as null | { inbox: (parts: unknown) => unknown } }));

vi.mock("@hardness/application/slack", async (importOriginal) => {
  const real = await importOriginal<Record<string, unknown>>();
  class Stub {}
  return {
    ...real,
    ConversationDrafter: class {
      constructor(deps: Record<string, (...args: never[]) => unknown>) {
        seen.drafter = deps;
      }
    },
    ConversationDrafts: Stub,
    ConversationActions: Stub,
    ThreadReplies: Stub,
  };
});
vi.mock("@hardness/application/agents", async (importOriginal) => ({ ...(await importOriginal<Record<string, unknown>>()), ConversationTruth: class {} }));
vi.mock("@hardness/adapters/persistence", async (importOriginal) => ({ ...(await importOriginal<Record<string, unknown>>()), PgDraftStore: class {} }));
vi.mock("../areas/slack.ts", () => ({
  pgSlackStores: () => ({ all: {} }),
  slackArea: (opts: { inbox: (parts: unknown) => unknown }) => {
    seen.area = opts;
    return { hub: { enabled: false, bot: () => null, senderFor: () => null, claimedBy: () => null } };
  },
}));

const { buildSlack } = await import("../slack.ts");

const tasks: Record<string, { state: string; resumeTo: string | null; session: null; title: string; evidence: null }> = {
  planning: { state: "test_design", resumeTo: null, session: null, title: "Plan me", evidence: null },
  stuck: { state: "escalated", resumeTo: "awaiting_ship", session: null, title: "Stuck", evidence: null },
};

function machine(): Machine {
  return {
    config: { stateDir: "/nowhere", retentionDays: 1, threadReplies: false, slackInbox: { enabled: false, rulesPath: null, markRead: false, scope: null, intervalMs: 60_000, digestAt: null }, statusReport: { slackChannel: null }, incidents: { slackChannel: null }, slack: null },
    db: {},
    policies: {},
    decisionTruth: {},
    github: {},
    bus: { publish: () => {} },
    agentDeps: null,
    channelClaims: { configOf: () => ({ conversation: { draft_expiry_hours: 24 } }) },
    pulls: { find: () => null },
    repoMap: { resolve: () => null },
    seams: {},
    settings: { port: () => ({ read: async () => ({ enabled: false }), write: async () => {}, onChange: () => () => {} }), enabled: () => false },
    serviceCredentials: { all: () => [], onChange: () => () => {} },
    decisionLog: {},
    compliance: {},
    pipeline: { get: async (id: string) => tasks[id] ?? null, prLinkOf: async () => null },
    backlog: { list: async () => [{ id: "a" }, { id: "b" }, { id: "c" }, { id: "d" }, { id: "e" }, { id: "f" }, { id: "g" }, { id: "h" }, { id: "i" }, { id: "j" }, { id: "k" }, { id: "l" }] },
  } as unknown as Machine;
}

function drafter(): Record<string, (...args: never[]) => unknown> {
  buildSlack(machine());
  seen.area!.inbox({ workspace: "T1", slack: {}, claims: { repoOf: () => null, configOf: () => ({}) }, isVip: () => false });
  return seen.drafter!;
}

describe("buildSlack: the card that conversation_reply reads (MX-002)", () => {
  it("gives the card's board column as its state, and an escalated card the column of the stage it resumes at", async () => {
    const card = drafter().card as (id: string) => Promise<{ state: string } | null>;
    expect((await card("planning"))!.state).toBe("Plan");
    expect((await card("stuck"))!.state).toBe("Ship");
  });

  it("gives the backlog rank as an ordinal", async () => {
    const rank = drafter().rank as (id: string) => Promise<string | null>;
    expect(await rank("a")).toBe("it ranks 1st of 12");
    expect(await rank("b")).toBe("it ranks 2nd of 12");
    expect(await rank("c")).toBe("it ranks 3rd of 12");
    expect(await rank("d")).toBe("it ranks 4th of 12");
    expect(await rank("k")).toBe("it ranks 11th of 12");
    expect(await rank("zz")).toBeNull();
  });
});
