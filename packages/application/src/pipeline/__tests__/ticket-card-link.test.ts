// A card made from a ticket is linked only to its own source: a Jira key a stranger wrote into a GitHub issue's title is not a link.
import { TestPipeline } from "@hardness/testing/pipeline";
import { FACTORY_DEFAULTS } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { PgTicketStore } from "@hardness/testing/adapters/persistence";
import { freshTestDatabase } from "@hardness/testing/database";
import { Pipeline } from "../pipeline.ts";
import { StubStages } from "../stages/stubs.ts";
import { TicketMachine, cardOnce } from "@application/tickets/ticket-machine.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  await db.query("truncate tickets");
});

const s = { score: 1, confidence: 0.9 };
const f = { value: false, p: 0.05 };
const y = { value: true, p: 0.95 };
const base = { description: "d", type: "Task", status: "open", priority: null, reporter: { id: "u" }, assignee: null, labels: [], components: [], links: { blocks: [], duplicates: [], epic: null }, comments: [], attachments: [], sprint: null, dueAt: null, createdAt: null, updatedAt: "t" };

function wire(over: { store?: PgTicketStore } = {}) {
  const pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, hasConfig: () => true, jiraSite: "https://acme.atlassian.net" });
  const machine = new TicketMachine({
    store: over.store ?? new PgTicketStore(db),
    port: () => ({ listInScope: async () => [], create: async () => { throw new Error("no create"); }, read: async () => { throw new Error("no"); }, comment: async () => {}, transition: async () => {}, link: async () => {} }),
    candidates: async () => [], config: async () => FACTORY_DEFAULTS, createCard: (input, key) => cardOnce(pipeline, input, key),
    validity: { decide: async () => ({ goal: y, criteria: y, scope: y, duplicate: { choice: "none", confidence: 0.9 }, project: y, reporter: y }) },
    assess: { decide: async () => Object.fromEntries([...["who", "what", "impact", "time", "demand", "files", "unknowns", "cross_team", "new_infra", "dependents", "traffic", "data_sensitivity", "reversibility", "regression", "compounding"].map((k) => [k, s]), ...["production_down", "data_loss", "security", "incident", "compliance_deadline"].map((k) => [k, f])]) as never },
    recommend: { decide: async () => ({ action: { choice: "schedule", confidence: 0.9 } }) }, reply: { write: async () => ({ reply: "no", confidence: 1 }) },
  });
  return { pipeline, machine };
}

describe("card()", () => {
  it("links no Jira issue for a GitHub ticket whose text names one", async () => {
    const { pipeline, machine } = wire();
    await machine.ingest({ ...base, tool: "github", id: "o/a#3", key: "o/a#3", title: "Crash, see FIN-1234", description: "also FIN-99", permalink: "https://github.com/o/a/issues/3" } as never, { repoPath: null, question: false });
    const card = await machine.card("o/a#3");
    const task = await pipeline.get(card.id);
    expect(task.jira ?? null).toBeNull();
    expect(JSON.stringify(task)).not.toContain('"key":"FIN-1234"');
  });

  it("links a Jira ticket to its own key and no other", async () => {
    const { pipeline, machine } = wire();
    await machine.ingest({ ...base, tool: "jira", id: "PAY-12", key: "PAY-12", title: "Refund fails, like FIN-1234", permalink: "https://acme.atlassian.net/browse/PAY-12" } as never, { repoPath: null, question: false });
    const task = await pipeline.get((await machine.card("PAY-12")).id);
    expect(task.jira?.key).toBe("PAY-12");
  });

  it("makes a card for the same key on each of two sites, each linked to its own issue, and asks which one a bare key means", async () => {
    const { pipeline, machine } = wire();
    for (const site of ["acme.atlassian.net", "beta.atlassian.net"]) {
      await machine.ingest({ ...base, tool: "jira", id: "PAY-12", key: "PAY-12", title: `on ${site}`, permalink: `https://${site}/browse/PAY-12`, site } as never, { repoPath: null, question: false });
    }
    expect((await machine.list()).map((t) => t.id)).toEqual(["acme.atlassian.net/PAY-12", "beta.atlassian.net/PAY-12"]);
    await expect(machine.card("PAY-12")).rejects.toThrow(/several Jira sites/);
    const beta = await pipeline.get((await machine.card("beta.atlassian.net/PAY-12")).id);
    const acme = await pipeline.get((await machine.card("acme.atlassian.net/PAY-12")).id);
    expect(beta.id).not.toBe(acme.id);
    expect([acme.jira?.site, beta.jira?.site]).toEqual(["acme.atlassian.net", "beta.atlassian.net"]);
    expect(beta.source).toMatchObject({ kind: "jira", key: "PAY-12", site: "beta.atlassian.net" });
    expect((await machine.view("acme.atlassian.net/PAY-12")).cardId).toBe(acme.id);
  });

  it("a card made and then not linked (the link write threw) is the card a retry returns, even after the claim is retaken: one card, linked", async () => {
    const store = new PgTicketStore(db);
    const { pipeline, machine } = wire({ store });
    await machine.ingest({ ...base, tool: "jira", id: "PAY-12", key: "PAY-12", title: "Refund fails", permalink: "https://acme.atlassian.net/browse/PAY-12" } as never, { repoPath: null, question: false });
    const real = store.setMachine.bind(store);
    let fail = true;
    store.setMachine = async (key, change) => {
      if (fail && change.cardId) { fail = false; throw new Error("crash before the link"); }
      return real(key, change);
    };
    await expect(machine.card("PAY-12")).rejects.toThrow("crash before the link");
    expect((await pipeline.list()).filter((t) => t.source?.kind === "jira")).toHaveLength(1);
    // The claim is still held (the process died): it is retaken after its time, and the tap comes again.
    await db.query("update tickets set card_claimed_at = now() - interval '11 minutes' where key = 'PAY-12'");
    const card = await machine.card("PAY-12");
    const cards = (await pipeline.list()).filter((t) => t.source?.kind === "jira");
    expect(cards).toHaveLength(1);
    expect(card.id).toBe(cards[0]!.id);
    expect((await store.get("PAY-12"))!.cardId).toBe(card.id);
    await expect(machine.card("PAY-12")).rejects.toThrow(/already has a card/);
  });
});
