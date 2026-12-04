// Each decline path tells ticket_reply why it declines (FX-002): the context it writes from carries the path's `replyPath`.
// An in-memory store stands in for Postgres: the test reads only what the reply pack is handed.
import { type CanonicalTicket, FACTORY_DEFAULTS } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import type { AssessAnswer } from "@hardness/domain/tickets";
import { TicketMachine } from "../ticket-machine.ts";
import type { TicketRow, TicketStore, Tickets } from "../tickets.ts";
import type { ValidityAnswer } from "../ticket-validity.ts";

const yes = { value: true, p: 0.95 };
const no = { value: false, p: 0.05 };
const goodValidity: ValidityAnswer = { goal: yes, criteria: yes, scope: yes, duplicate: { choice: "none", confidence: 0.9 }, project: yes, reporter: yes };
// A quiet ticket: no rule overrides what ticket_recommend chose (the machine test's `silent` answer).
const half = { score: 0.5, confidence: 1 };
const assessAnswer = { who: half, what: half, impact: half, time: half, demand: half, files: half, unknowns: half, cross_team: half, new_infra: half, dependents: half, traffic: half, data_sensitivity: half, reversibility: half, regression: { score: 1, confidence: 1 }, compounding: { score: 0, confidence: 1 }, production_down: no, data_loss: no, security: no, incident: no, compliance_deadline: no } as AssessAnswer;

const ticket: CanonicalTicket = {
  tool: "jira", id: "PAY-12", key: "PAY-12", title: "Refund fails", description: "It fails.", type: "Task", status: "To Do", priority: "High",
  reporter: { id: "u1", name: "Ana" }, assignee: "bo", labels: [], components: [], links: { blocks: [], duplicates: [], epic: null },
  comments: [], attachments: [], sprint: null, dueAt: null, createdAt: null, updatedAt: "2026-11-05T10:00:00Z", permalink: "https://x/browse/PAY-12",
};

function memoryStore(): TicketStore {
  const rows = new Map<string, TicketRow>();
  const at = (key: string) => {
    const row = rows.get(key);
    if (!row) throw new Error(`no ticket ${key}`);
    return row;
  };
  return {
    read: async (t) => {
      const row: TicketRow = rows.get(t.key) ?? { id: t.key, key: t.key, site: null, canonical: t, assessments: [], cardId: null, drafts: [], clocks: {}, machineStatus: null, machineLinks: [], createdAt: new Date(0), updatedAt: new Date(0) };
      rows.set(t.key, { ...row, canonical: t });
      return rows.get(t.key)!;
    },
    get: async (key) => rows.get(key) ?? null,
    list: async () => [...rows.values()],
    setMachine: async (key, change) => {
      const row = at(key);
      rows.set(key, { ...row, ...(change.status !== undefined ? { machineStatus: change.status } : {}), ...(change.links ? { machineLinks: change.links } : {}), ...(change.cardId !== undefined ? { cardId: change.cardId } : {}) });
    },
    claimCard: async () => true,
    releaseCard: async () => {},
    appendAssessment: async (key, entry) => void rows.set(key, { ...at(key), assessments: [...at(key).assessments, entry] }),
    setDrafts: async (key, drafts) => void rows.set(key, { ...at(key), drafts }),
    updateDrafts: async (key, change) => void rows.set(key, { ...at(key), drafts: change(at(key).drafts) }),
    setClocks: async (key, clocks) => void rows.set(key, { ...at(key), clocks }),
  };
}

function setup(recommend = "schedule") {
  const write = vi.fn(async (_context: Record<string, unknown>) => ({ reply: "Not planned now.", confidence: 0.9 }));
  const port = {} as Tickets;
  const machine = new TicketMachine({
    store: memoryStore(),
    port: () => port,
    candidates: async () => [],
    config: async () => FACTORY_DEFAULTS,
    createCard: async () => ({ id: "card-1" }),
    validity: { decide: async () => goodValidity },
    assess: { decide: async () => assessAnswer },
    recommend: { decide: async () => ({ action: { choice: recommend, confidence: 0.9 } }) },
    reply: { write },
    now: () => new Date("2026-11-05T12:00:00Z"),
  } as unknown as ConstructorParameters<typeof TicketMachine>[0]);
  return { machine, write };
}

describe("the reply path each decline hands ticket_reply (FX-002)", () => {
  it("a question ticket is declined as a question", async () => {
    const { machine, write } = setup();
    await machine.ingest(ticket, { repoPath: "/r/a", question: true });
    expect(write).toHaveBeenCalledTimes(1);
    expect(write.mock.calls[0]![0]).toMatchObject({ replyPath: "question" });
  });

  it("a ticket that ticket_recommend declines is a recommended decline", async () => {
    const { machine, write } = setup("decline");
    await machine.ingest(ticket, { repoPath: "/r/a", question: false });
    expect(write).toHaveBeenCalledTimes(1);
    expect(write.mock.calls[0]![0]).toMatchObject({ replyPath: "recommended decline" });
  });

  it("a ticket declined from the backlog says so", async () => {
    const { machine, write } = setup();
    await machine.ingest(ticket, { repoPath: "/r/a", question: false });
    await machine.declineFromBacklog([{ kind: "jira", key: "PAY-12", url: "u", issueType: null }]);
    expect(write).toHaveBeenCalledTimes(1);
    expect(write.mock.calls[0]![0]).toMatchObject({ replyPath: "declined from the backlog" });
  });
});
