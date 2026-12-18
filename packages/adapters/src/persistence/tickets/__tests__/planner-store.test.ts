// The planner store's change log: one row per entity, noted in the same transaction as the write.
import { randomUUID } from "node:crypto";

import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { streamChangeLog } from "../../tasks/stream-changes.ts";
import { PgPlannerStore } from "../planner-store.ts";

let db: DataSource;
beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});

describe("the stream's log", () => {
  it("keeps one row per entity, its last change or its deletion, and reads its value in the replay's snapshot", async () => {
    const store = new PgPlannerStore(db, streamChangeLog());
    const once = () => ({ route: "r", key: randomUUID(), hash: "h", answer: (row: { id: string }) => ({ id: row.id }) });
    const id = randomUUID();
    const made = await store.create("label", id, { name: "bug", hue: 0, excludedFromCapacity: false }, once());
    const edited = await store.patch("label", id, { hue: 3 }, made.row!.seq);
    const rows = () => db.query("select seq, entity, id, op from changes where id = $1", [id]);
    expect(await rows()).toEqual([{ seq: String(edited.seq), entity: "label", id, op: "update" }]);
    expect([...(await store.values(db.manager, "label", [id, randomUUID()])).entries()]).toEqual([[id, { id, seq: edited.seq, name: "bug", hue: 3, excludedFromCapacity: false }]]);
    const gone = await store.remove("label", id);
    expect(await rows()).toEqual([{ seq: String(gone.seq), entity: "label", id, op: "delete" }]);
    expect((await store.values(db.manager, "label", [id])).size).toBe(0);
    // Rolled back, nothing is noted.
    await expect(store.create("label", id, { name: "again" }, once())).rejects.toMatchObject({ code: "id_taken" });
    expect(await rows()).toHaveLength(1);
  });
});
