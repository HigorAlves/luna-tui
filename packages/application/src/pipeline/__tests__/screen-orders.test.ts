// The safety screen reads the text of a work order that a client sends: a Luna Notch ticket, a session's ticket and a tracker source.
// An operator's own ticket (`luna`, `by: "person"`) is not screened. A batch refuses a held source and marks a released one, as `createTask` does.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import { HeldSafetyError } from "@application/tickets/ticket-refusals.ts";
import { freshTestDatabase } from "@hardness/testing/database";
import { trustOf } from "@hardness/domain/shared";
import { StubStages } from "../stages/stubs.ts";

let db: DataSource;
const stubs = new StubStages();

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
});

const count = async (): Promise<number> => Number((await db.query("select count(*)::int as n from tasks"))[0].n);
const verdict = (v: "safe" | "suspicious" | "unsafe") => vi.fn(async (_text: { key: string; title: string; description: string }) => ({ verdict: v }));
const make = (over: Record<string, unknown> = {}) => new TestPipeline(db, stubs.runnerFor, { inline: true, hasConfig: () => true, ...over });

const notch = { kind: "notch" as const, ref: "LUNA-1", id: "n1" };
const session = { kind: "luna" as const, by: "session" as const };
const person = { kind: "luna" as const, by: "person" as const };
const gh = { kind: "github" as const, repo: "o/r", number: 7, url: "https://github.com/o/r/issues/7", authorAssociation: "OWNER" };

describe("a work order that a client sends is screened", () => {
  it("reads the title, the description and the criteria of a Notch ticket and of a session's ticket", async () => {
    for (const source of [notch, session]) {
      await db.query("truncate tasks cascade");
      const screenText = verdict("safe");
      const p = make({ screenText });
      const task = await p.createTask({ title: "Fix login", description: "It fails on save.", criteria: ["Saves twice"], source });
      expect(task.source).toEqual(source);
      expect(screenText).toHaveBeenCalledTimes(1);
      const text = screenText.mock.calls[0]![0];
      expect(text.title).toBe("Fix login");
      expect(text.description).toContain("It fails on save.");
      expect(text.description).toContain("Saves twice");
      await p.shutdown();
    }
  });

  it("holds an unsafe or suspicious order: 409 held_safety, and no task, from createTask, createTaskOnce and createBatch", async () => {
    for (const v of ["suspicious", "unsafe"] as const) {
      const p = make({ screenText: verdict(v) });
      for (const source of [notch, session]) {
        await expect(p.createTask({ title: "t", source })).rejects.toBeInstanceOf(HeldSafetyError);
        await expect(p.createTaskOnce({ title: "t", source }, "k1")).rejects.toBeInstanceOf(HeldSafetyError);
        await expect(p.createBatch([{ ref: "a", idempotencyKey: "ka", title: "ok", source: person }, { ref: "b", idempotencyKey: "kb", title: "bad", source }])).rejects.toBeInstanceOf(HeldSafetyError);
      }
      expect(await count()).toBe(0);
      await p.shutdown();
    }
  });

  it("does not screen an operator's own ticket, a card with no source, or an internal order", async () => {
    const screenText = verdict("unsafe");
    const p = make({ screenText });
    await p.createTask({ title: "mine", source: person });
    await p.createTask({ title: "none" });
    await p.createTaskOnce({ title: "once", source: person }, "k2");
    await p.createBatch([{ ref: "a", idempotencyKey: "ka", title: "a", source: person }]);
    expect(screenText).not.toHaveBeenCalled();
    expect(await count()).toBe(4);
    await p.shutdown();
  });

  it("screens a tracker source only when the client sent it", async () => {
    const screenText = verdict("unsafe");
    const p = make({ screenText });
    // An intake made the card after the ticket machine screened the ticket: no second screen.
    await p.createTask({ title: "from the intake", source: gh });
    expect(screenText).not.toHaveBeenCalled();
    await expect(p.createTask({ title: "from a client", source: gh }, { client: true })).rejects.toBeInstanceOf(HeldSafetyError);
    await expect(p.createTaskOnce({ title: "from a client", source: { ...gh, number: 8 } }, "k3", { client: true })).rejects.toBeInstanceOf(HeldSafetyError);
    await expect(p.createBatch([{ ref: "a", idempotencyKey: "ka", title: "a", source: { ...gh, number: 9 } }], { client: true })).rejects.toBeInstanceOf(HeldSafetyError);
    expect(await count()).toBe(1);
    await p.shutdown();
  });

  it("goes on when no screen is wired", async () => {
    const p = make();
    await p.createTask({ title: "t", source: notch });
    expect(await count()).toBe(1);
    await p.shutdown();
  });
});

describe("createBatch keeps the second line of the screen", () => {
  const jira = { kind: "jira" as const, key: "PAY-1", url: "https://x/PAY-1", issueType: null };

  it("refuses a row whose source the screen holds, and makes none of the rows", async () => {
    const p = make({ sourceHeld: async (s: { kind: string } | null) => s?.kind === "jira" });
    await expect(p.createBatch([{ ref: "a", idempotencyKey: "ka", title: "a", source: person }, { ref: "b", idempotencyKey: "kb", title: "b", source: jira }])).rejects.toBeInstanceOf(HeldSafetyError);
    expect(await count()).toBe(0);
    await p.shutdown();
  });

  it("marks the source of a released ticket, so the card runs untrusted", async () => {
    const p = make({ sourceReleased: async () => true });
    const [made] = await p.createBatch([{ ref: "a", idempotencyKey: "ka", title: "a", source: jira }]);
    expect((made!.task.source as { safetyReleased?: boolean }).safetyReleased).toBe(true);
    expect(trustOf(made!.task)).toBe("untrusted");
    // A retry with the same body answers the same task: the hash is of the order as it came.
    const again = await p.createBatch([{ ref: "a", idempotencyKey: "ka", title: "a", source: jira }]);
    expect(again[0]).toMatchObject({ created: false, task: { id: made!.task.id } });
    await p.shutdown();
  });

  it("answers the bare Jira key that two sites hold with HeldSafetyError", async () => {
    const p = make({ sourceHeld: async () => "site_required" });
    const error = await p.createBatch([{ ref: "a", idempotencyKey: "ka", title: "a", source: jira }]).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(HeldSafetyError);
    expect((error as HeldSafetyError).reason).toBe("site_required");
    await p.shutdown();
  });
});
