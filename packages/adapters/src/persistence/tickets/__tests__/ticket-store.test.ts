import type { CanonicalTicket } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { ReleaseDeletedCards1794800000000 } from "../../migrations/1794800000000-ReleaseDeletedCards.ts";
import { AddTicketSite1795500000000 } from "../../migrations/1795500000000-AddTicketSite.ts";
import { PgTaskStore } from "../../tasks/task-store.ts";
import { PgTicketStore } from "../ticket-store.ts";

let db: DataSource;
let store: PgTicketStore;
beforeAll(async () => {
  db = await freshTestDatabase();
  store = new PgTicketStore(db);
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tickets");
});

const ticket = (over: Partial<CanonicalTicket> = {}): CanonicalTicket => ({
  tool: "jira", id: "PAY-12", key: "PAY-12", title: "Refund fails", description: "It fails.", type: "Bug", status: "To Do", priority: "High",
  reporter: { id: "u1", name: "Ana" }, assignee: "bo", labels: [], components: [], links: { blocks: [], duplicates: [], epic: null },
  comments: [], attachments: [], sprint: null, dueAt: null, createdAt: null, updatedAt: null, permalink: "https://x/browse/PAY-12", ...over,
});

describe("the ticket store", () => {
  it("keeps one object per key", async () => {
    await store.read(ticket());
    await store.read(ticket({ title: "Refund fails again" }));
    const all = await store.list();
    expect(all).toHaveLength(1);
    expect(all[0]!.canonical.title).toBe("Refund fails again");
  });

  it("a re-read never overwrites what the machine owns", async () => {
    await store.read(ticket());
    await store.setMachine("PAY-12", { status: "assessed", links: [{ kind: "card", target: "c1" }], cardId: "c1" });
    await store.appendAssessment("PAY-12", { at: "2026-11-05T00:00:00Z", outcome: "workable" });
    await store.setDrafts("PAY-12", [{ id: "d1", kind: "assessment", text: "t" }]);
    const row = await store.read(ticket({ description: "edited in Jira", reporter: { id: "u9", name: "Zed" } }));
    expect(row.canonical.description).toBe("edited in Jira");
    expect(row.canonical.reporter?.id).toBe("u9");
    expect(row.machineStatus).toBe("assessed");
    expect(row.machineLinks).toEqual([{ kind: "card", target: "c1" }]);
    expect(row.cardId).toBe("c1");
    expect(row.assessments).toHaveLength(1);
    expect(row.drafts).toHaveLength(1);
  });

  it("gets one by key and answers null for an unknown one", async () => {
    expect(await store.get("NOPE-1")).toBeNull();
    await store.read(ticket());
    expect((await store.get("PAY-12"))?.key).toBe("PAY-12");
  });

  it("keeps the last 20 assessments, newest last", async () => {
    await store.read(ticket());
    for (let i = 1; i <= 25; i++) await store.appendAssessment("PAY-12", { n: i });
    const row = (await store.get("PAY-12"))!;
    expect(row.assessments).toHaveLength(20);
    expect(row.assessments[0]).toEqual({ n: 6 });
    expect(row.assessments.at(-1)).toEqual({ n: 25 });
  });

  it("changes drafts under a row lock: a conditional change that refuses leaves them alone, and two in flight do not both win", async () => {
    await store.read(ticket());
    await store.setDrafts("PAY-12", [{ id: "d", status: "waiting" }]);
    let won = 0;
    const claim = () => store.updateDrafts("PAY-12", (ds) => (ds[0]!.status === "waiting" ? (won++, [{ ...ds[0]!, status: "posting" }]) : ds));
    await Promise.all([claim(), claim()]);
    expect(won).toBe(1);
    expect((await store.get("PAY-12"))!.drafts).toEqual([{ id: "d", status: "posting" }]);
  });

  it("keeps the clocks", async () => {
    await store.read(ticket());
    await store.setClocks("PAY-12", { acknowledgeBy: "2026-11-06T00:00:00Z" });
    expect((await store.get("PAY-12"))?.clocks).toEqual({ acknowledgeBy: "2026-11-06T00:00:00Z" });
  });

  it("a ticket is free again when its card is deleted, and no other ticket is touched", async () => {
    await store.read(ticket());
    await store.read(ticket({ id: "PAY-13", key: "PAY-13" }));
    const tasks = new PgTaskStore(db);
    const card = await tasks.createTask({ title: "Refund fails", description: "", criteria: "" } as never);
    await store.setMachine("PAY-12", { status: "carded", cardId: card.id, links: [{ kind: "repo", target: "/r" }] });
    await store.setMachine("PAY-13", { status: "carded", cardId: "00000000-0000-4000-8000-000000000001" });
    await tasks.deleteTask(card.id);
    const row = (await store.get("PAY-12"))!;
    expect([row.cardId, row.machineStatus, row.machineLinks]).toEqual([null, null, [{ kind: "repo", target: "/r" }]]);
    expect(await store.claimCard("PAY-12", new Date(), 60_000)).toBe(true);
    expect((await store.get("PAY-13"))!.cardId).toBe("00000000-0000-4000-8000-000000000001");
  });

  it("the migration frees the tickets of cards deleted before this, and leaves a live card's ticket alone", async () => {
    await store.read(ticket());
    await store.read(ticket({ id: "PAY-13", key: "PAY-13" }));
    const card = await new PgTaskStore(db).createTask({ title: "Live", description: "", criteria: "" } as never);
    await store.setMachine("PAY-12", { status: "carded", cardId: "00000000-0000-4000-8000-000000000001" });
    await store.setMachine("PAY-13", { status: "carded", cardId: card.id });
    await new ReleaseDeletedCards1794800000000().up(db.createQueryRunner());
    expect([(await store.get("PAY-12"))!.cardId, (await store.get("PAY-12"))!.machineStatus]).toEqual([null, null]);
    expect([(await store.get("PAY-13"))!.cardId, (await store.get("PAY-13"))!.machineStatus]).toEqual([card.id, "carded"]);
  });
});

describe("the ticket store over two Jira sites", () => {
  const on = (site: string, over: Partial<CanonicalTicket> = {}) => ticket({ permalink: `https://${site}/browse/PAY-12`, site, ...over });
  const ACME = "acme.atlassian.net";
  const BETA = "beta.atlassian.net";

  it("keeps the same key on two sites as two tickets, and changes only the one an id names", async () => {
    await store.read(on(ACME, { title: "acme" }));
    await store.read(on(BETA, { title: "beta" }));
    expect((await store.list()).map((r) => [r.id, r.key, r.site])).toEqual([[`${ACME}/PAY-12`, "PAY-12", ACME], [`${BETA}/PAY-12`, "PAY-12", BETA]]);
    const id = `${BETA}/PAY-12`;
    await store.setMachine(id, { status: "assessed", cardId: "c1" });
    await store.appendAssessment(id, { outcome: "workable" });
    await store.setDrafts(id, [{ id: "d" }]);
    await store.updateDrafts(id, (d) => [...d, { id: "e" }]);
    await store.setClocks(id, { seen: true });
    expect(await store.get(id)).toMatchObject({ machineStatus: "assessed", cardId: "c1", assessments: [{ outcome: "workable" }], drafts: [{ id: "d" }, { id: "e" }], clocks: { seen: true } });
    expect(await store.get(`${ACME}/PAY-12`)).toMatchObject({ machineStatus: null, cardId: null, assessments: [], drafts: [], clocks: {}, canonical: { title: "acme" } });
    expect(await store.claimCard(id, new Date(), 1000)).toBe(false);
    expect(await store.claimCard(`${ACME}/PAY-12`, new Date(), 1000)).toBe(true);
    await store.releaseCard(`${ACME}/PAY-12`);
    expect(await store.claimCard(`${ACME}/PAY-12`, new Date(), 1000)).toBe(true);
  });

  it("takes a bare key while one site has it, and refuses it with two", async () => {
    await store.read(on(ACME));
    expect((await store.get("PAY-12"))?.site).toBe(ACME);
    await store.read(on(BETA));
    await expect(store.get("PAY-12")).rejects.toThrow(/several Jira sites/);
    await expect(store.setClocks("PAY-12", {})).rejects.toThrow(/several Jira sites/);
    expect(await store.get("gone.atlassian.net/PAY-12")).toBeNull();
  });

  it("gives a row that named no site to the one that reads it", async () => {
    await store.read(ticket({ permalink: "" }));
    await store.setMachine("PAY-12", { status: "assessed" });
    await store.read(on(ACME));
    expect((await store.list()).map((r) => [r.site, r.machineStatus])).toEqual([[ACME, "assessed"]]);
  });

  it("goes up from rows keyed by key alone, and down again to one row per key", async () => {
    const migration = new AddTicketSite1795500000000();
    const runner = db.createQueryRunner();
    try {
      await store.read(on(ACME));
      await store.read(ticket({ tool: "github", id: "o/a#3", key: "o/a#3", permalink: "https://github.com/o/a/issues/3" }));
      await migration.down(runner);
      expect(((await db.query("select key from tickets")) as Array<{ key: string }>).map((r) => r.key).sort()).toEqual(["PAY-12", "o/a#3"]);
      await migration.up(runner);
      expect((await store.list()).map((r) => r.site).sort()).toEqual([ACME, null]);
      await store.read(on(BETA));
      await migration.down(runner);
      expect(await db.query("select count(*)::int as n from tickets where key = 'PAY-12'")).toEqual([{ n: 1 }]);
      await migration.up(runner);
    } finally {
      await runner.release();
    }
  });
});
