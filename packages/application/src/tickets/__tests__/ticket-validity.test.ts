import type { CanonicalTicket } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import type { Near } from "@hardness/domain/shared";
import { type ValidityAnswer, buildValidityContext, checkValidity, validityOf } from "../ticket-validity.ts";

const yes = (p = 0.95) => ({ value: p >= 0.5, p });
const no = (p = 0.05) => ({ value: p >= 0.5, p });
const good: ValidityAnswer = { goal: yes(), criteria: yes(), scope: yes(), duplicate: { choice: "none", confidence: 0.9 }, project: yes() };
const shortlist: Near[] = [{ id: "card-1", kind: "open", score: 0.6 }];

describe("validity, by script over the pack's answers", () => {
  it("calls a ticket workable when it has a goal, criteria, a bounded scope and a project", () => {
    expect(validityOf(good, shortlist, true)).toEqual({ outcome: "workable", missing: [], duplicateOf: null, reporterReachable: true, criteriaMet: true });
  });

  it("says exactly what is missing, in fixed words, when a bar is not met", () => {
    const v = validityOf({ ...good, goal: no(), criteria: yes(0.55), scope: yes() }, shortlist, true);
    expect(v.outcome).toBe("needs_info");
    expect(v.missing).toEqual(["what outcome is wanted", "steps to reproduce it, or what done looks like"]);
  });

  it("names the duplicate only when the pack is sure, and of which card", () => {
    expect(validityOf({ ...good, duplicate: { choice: "slot1", confidence: 0.9 } }, shortlist, true)).toMatchObject({ outcome: "duplicate", duplicateOf: "card-1" });
    expect(validityOf({ ...good, duplicate: { choice: "slot1", confidence: 0.4 } }, shortlist, true).outcome).toBe("workable");
    expect(validityOf({ ...good, duplicate: { choice: "slot3", confidence: 0.99 } }, shortlist, true).outcome).toBe("workable");
  });

  it("is not ours when the pack is sure it names no project or repository of ours", () => {
    expect(validityOf({ ...good, project: no() }, shortlist, true).outcome).toBe("not_ours");
    expect(validityOf({ ...good, project: yes(0.5) }, shortlist, true)).toMatchObject({ outcome: "needs_info", missing: ["which project or repository this is for"] });
  });

  it("keeps an unreachable reporter as a fact for the assessment, not as a reason to stop", () => {
    expect(validityOf(good, shortlist, false)).toMatchObject({ outcome: "workable", reporterReachable: false });
    expect(validityOf(good, shortlist, true)).toMatchObject({ reporterReachable: true });
  });
});

describe("the validity call", () => {
  const ticket = { key: "PAY-12", title: "Fails <b>now</b>", description: "x".repeat(9000), type: null, priority: null, reporter: { id: "u", name: "Ana" }, labels: ["a"], sprint: null, dueAt: null, comments: [{ author: "Bo", text: "hi @all closes #3", at: null }] } as unknown as CanonicalTicket;
  const enrichment = { linked: ["PAY-30"], epic: null, recent: [], files: ["a.ts"], shortlist };

  it("hands the pack the ticket flattened and capped, as data", () => {
    const ctx = buildValidityContext(ticket, enrichment, [{ id: "card-1", kind: "open", title: "A card", text: "its text" }]);
    expect(ctx.title).toBe("Fails &lt;b&gt;now&lt;/b&gt;");
    expect(ctx.description.length).toBeLessThanOrEqual(4000);
    expect(ctx.comments[0]!.text).not.toContain("@all");
    expect(ctx.candidates).toEqual([{ slot: 1, kind: "open", title: "A card", summary: "its text" }]);
    expect(ctx.reachable).toBe(true);
  });

  it("makes one call, and a failed call is no outcome: the ticket is not assessed", async () => {
    const decide = vi.fn(async () => good);
    expect((await checkValidity({ decide }, ticket, enrichment, [{ id: "card-1", kind: "open", title: "A card", text: "t" }]))?.outcome).toBe("workable");
    expect(decide).toHaveBeenCalledTimes(1);
    expect((await checkValidity({ decide }, { ...ticket, reporter: null }, enrichment, []))?.reporterReachable).toBe(false);
    expect(await checkValidity({ decide: async () => { throw new Error("down"); } }, ticket, enrichment, [])).toBeNull();
  });
});

describe("the validity context's comments (MA-005, MA-004)", () => {
  const enrichment = { linked: [], epic: null, recent: [], files: [], shortlist: [] };
  const ticketWith = (comments: Array<{ author: string; text: string; at: string | null; byMachine?: true }>) =>
    ({ key: "PAY-12", title: "t", description: "d", type: null, priority: null, reporter: { id: "u", name: "Ana" }, labels: [], sprint: null, dueAt: null, comments }) as unknown as CanonicalTicket;

  it("keeps the ten newest comments of twelve, oldest first", () => {
    const ctx = buildValidityContext(ticketWith(Array.from({ length: 12 }, (_, i) => ({ author: "Bo", text: `c${i + 1}`, at: null }))), enrichment, []);
    expect(ctx.comments.map((c) => c.text)).toEqual(["c3", "c4", "c5", "c6", "c7", "c8", "c9", "c10", "c11", "c12"]);
  });

  it("passes the machine's mark through, and marks no person's comment", () => {
    const ctx = buildValidityContext(ticketWith([{ author: "Luna", text: "Which browser?", at: null, byMachine: true }, { author: "Ana", text: "Firefox", at: null }]), enrichment, []);
    expect(ctx.comments[0]).toMatchObject({ author: "Luna", byMachine: true });
    expect(ctx.comments[1]).not.toHaveProperty("byMachine");
  });
});
