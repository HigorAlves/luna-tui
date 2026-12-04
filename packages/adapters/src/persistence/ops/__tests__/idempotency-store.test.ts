// The keys' table: one winner per key, a conflict for another request, a month's life, and a create whose
// rows, key and answer are one transaction.
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { freshTestDatabase } from "@hardness/testing/database";
import { PgIdempotencyStore } from "../idempotency-store.ts";

let db: DataSource;
let store: PgIdempotencyStore;
beforeAll(async () => {
  db = await freshTestDatabase();
  store = new PgIdempotencyStore(db);
  await db.query("create table made (name text)");
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate idempotency_keys, made");
});
const request = { route: "POST /x", key: "k", hash: "h" };
const age = (days: number) => db.query("update idempotency_keys set at = now() - make_interval(days => $1)", [days]);

describe("reserve", () => {
  it("lets one of many racing calls in; the rest are pending until it answers, then get the answer", async () => {
    const held = await Promise.all(Array.from({ length: 8 }, () => store.reserve(request)));
    expect(held.map((h) => h.state).sort()).toEqual(["mine", ...Array(7).fill("pending")]);
    await store.record(request, { status: 201, body: { id: 1 } });
    expect(await store.reserve(request)).toEqual({ state: "answered", answer: { status: 201, body: { id: 1 } } });
    expect(await store.reserve({ ...request, hash: "other" })).toEqual({ state: "conflict" });
    expect(await store.reserve({ ...request, route: "POST /y" })).toEqual({ state: "mine" });
  });
  it("frees a released key, and never an answered one", async () => {
    await store.reserve(request);
    await store.release(request);
    expect(await store.reserve({ ...request, hash: "other" })).toEqual({ state: "mine" });
    await store.record(request, { status: 204, body: null });
    await store.release(request);
    expect(await store.reserve({ ...request, hash: "other" })).toEqual({ state: "answered", answer: { status: 204, body: null } });
  });
  it("holds a key 30 days: then it is free, pruned or not", async () => {
    await store.reserve(request);
    await age(29);
    expect(await store.prune()).toBe(0);
    expect(await store.reserve(request)).toEqual({ state: "pending" });
    await age(31);
    expect(await store.reserve({ ...request, hash: "other" })).toEqual({ state: "mine" });
    await age(31);
    expect(await store.prune()).toBe(1);
  });
});

describe("createOnce", () => {
  const make = (name: string) => store.createOnce(request, async (tx) => {
    await tx.query("insert into made values ($1)", [name]);
    await tx.query("select pg_sleep(0.02)");
    return { status: 201, body: { name } };
  });
  const made = async () => (await db.query("select name from made")).map((r: { name: string }) => r.name);

  it("makes one for racing calls, and each is answered it", async () => {
    const all = await Promise.all([make("a"), make("a"), make("a")]);
    expect(all.filter((r) => "replayed" in r && !r.replayed)).toHaveLength(1);
    for (const r of all) expect(r).toMatchObject({ answer: { status: 201, body: { name: "a" } } });
    expect(await made()).toEqual(["a"]);
  });
  it("keeps neither the rows nor the key when it throws, so it is never pending", async () => {
    await expect(store.createOnce(request, async (tx) => {
      await tx.query("insert into made values ('x')");
      throw new Error("boom");
    })).rejects.toThrow("boom");
    expect(await made()).toEqual([]);
    expect(await make("b")).toMatchObject({ replayed: false });
    expect(await store.createOnce({ ...request, hash: "other" }, async () => ({ status: 201, body: {} }))).toEqual({ refused: "conflict" });
  });
});
