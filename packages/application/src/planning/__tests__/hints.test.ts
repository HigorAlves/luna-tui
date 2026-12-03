import { NO_PLAN } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { FakePlannerStore } from "@hardness/testing/planner-fakes";
import { TicketHints } from "../hints.ts";

describe("TicketHints", () => {
  const world = () => {
    const store = new FakePlannerStore();
    store.put("label", "l1", { name: "Backend" });
    store.put("label", "l2", { name: "Bug" });
    store.put("comment", "c1", { author: "person", name: "Ana", body: "please keep the API", kind: "note", at: "2026-12-01T00:00:00.000Z" }, "t1");
    store.put("comment", "c2", { author: "machine", name: null, body: "machine says", kind: "status", at: "2026-12-01T00:01:00.000Z" }, "t1");
    store.put("comment", "c3", { author: "person", name: "Ana", body: "other ticket", kind: "note", at: "2026-12-01T00:02:00.000Z" }, "t2");
    return store;
  };

  it("gives the people's comments of this ticket, the labels that exist, and what a person set", async () => {
    const hints = await new TicketHints(world(), async () => ({ ...NO_PLAN, estimateMinutes: 30 })).of("t1");
    expect(hints.comments).toHaveLength(1);
    expect(hints.comments[0]).toMatchObject({ author: { kind: "person", name: "Ana" } });
    expect(hints.comments[0]!.body).toContain("please keep the API");
    expect(hints.labels).toEqual([{ id: "l1", name: "Backend" }, { id: "l2", name: "Bug" }]);
    expect(hints.set).toEqual({ estimateMinutes: true, labels: false });
  });

  it("keeps the labels within what a stage input holds, so many labels never fail a run", async () => {
    const store = new FakePlannerStore();
    for (let i = 0; i < 250; i++) store.put("label", `l${i}`, { name: `L${i}` });
    expect((await new TicketHints(store, async () => null).of("t1")).labels).toHaveLength(200);
  });

  it("says nothing was set for a ticket with no plan row", async () => {
    expect((await new TicketHints(world(), async () => null).of("t1")).set).toEqual({ estimateMinutes: false, labels: false });
  });
});
