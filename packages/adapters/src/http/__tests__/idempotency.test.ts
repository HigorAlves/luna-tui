// `Idempotency-Key` as a route's middleware: what a retry is answered, and what is never done twice.
import { Hono } from "hono";
import { beforeEach, describe, expect, it } from "vitest";

import type { IdempotencyStore, KeyedAnswer, KeyedRequest } from "@hardness/application/ops";
import { requestHash } from "@hardness/application/ops";
import { idempotent } from "../idempotency.ts";
import { HttpProblem, problemOf } from "../problem.ts";
import { BadRequest } from "../routes/kit.ts";

class FakeStore implements IdempotencyStore {
  readonly rows = new Map<string, { hash: string; answer: KeyedAnswer | null }>();
  failRecord = false;
  async reserve({ route, key, hash }: KeyedRequest) {
    const row = this.rows.get(`${route} ${key}`);
    if (!row) return this.rows.set(`${route} ${key}`, { hash, answer: null }), { state: "mine" as const };
    if (row.hash !== hash) return { state: "conflict" as const };
    return row.answer ? { state: "answered" as const, answer: row.answer } : { state: "pending" as const };
  }
  async record({ route, key }: Pick<KeyedRequest, "route" | "key">, answer: KeyedAnswer) {
    if (this.failRecord) throw new Error("database is down");
    this.rows.get(`${route} ${key}`)!.answer = answer;
  }
  async release({ route, key }: Pick<KeyedRequest, "route" | "key">) {
    this.rows.delete(`${route} ${key}`);
  }
  async prune() {
    return 0;
  }
}

let store: FakeStore;
let sends: unknown[];
let answer: () => Response | Promise<Response>;
const build = (required: boolean) => {
  const app = new Hono();
  app.onError((error, c) => (error instanceof HttpProblem ? problemOf(c, error) : error instanceof BadRequest ? c.json({ error: "invalid_request", message: error.message }, 400) : c.json({ error: "internal", message: error.message }, 500)));
  app.post("/items/:id/reply", idempotent(store, "POST /items/{id}/reply", { required }), async (c) => {
    sends.push(await c.req.json());
    return answer();
  });
  app.post("/bare", idempotent(store, "POST /bare", { required }), async () => {
    sends.push("bare");
    return answer();
  });
  return app;
};
const post = (key: string | null, body: unknown = { text: "hi" }, path = "/items/1/reply", required = true) =>
  build(required).request(path, { method: "POST", ...(body === undefined ? {} : { body: typeof body === "string" ? body : JSON.stringify(body) }), headers: { "content-type": "application/json", ...(key === null ? {} : { "idempotency-key": key }) } });

beforeEach(() => {
  store = new FakeStore();
  sends = [];
  answer = () => Response.json({ id: "m1" }, { status: 201 });
});

describe("a key's first request", () => {
  it("is done once: the same request again is answered what it answered, whatever the order of its fields", async () => {
    expect((await post("k", { text: "hi", to: "x" })).status).toBe(201);
    const again = await post("k", { to: "x", text: "hi" });
    expect([again.status, again.headers.get("idempotency-replayed"), await again.json()]).toEqual([201, "true", { id: "m1" }]);
    expect(sends).toHaveLength(1);
  });

  it("keeps an answer with no body", async () => {
    answer = () => new Response(null, { status: 204 });
    await post("k", undefined, "/bare");
    const again = await post("k", undefined, "/bare");
    expect([again.status, await again.text()]).toEqual([204, ""]);
    expect(sends).toHaveLength(1);
  });

  it("makes another body, one more field, another item and another query a conflict (409), and sends nothing", async () => {
    const rows: [string, unknown, string][] = [
      ["another body", { text: "bye" }, "/items/1/reply"],
      ["one more field", { text: "hi", extra: null }, "/items/1/reply"],
      ["another item", { text: "hi" }, "/items/2/reply"],
      ["another query", { text: "hi" }, "/items/1/reply?dry=1"],
    ];
    for (const [what, body, path] of rows) {
      store = new FakeStore();
      sends = [];
      await post("k");
      const other = await post("k", body, path);
      expect([other.status, await other.json()], what).toMatchObject([409, { error: "idempotency_conflict" }]);
      expect(sends, what).toHaveLength(1);
    }
  });

  it("is another key's own, and another route's own", async () => {
    await post("k1");
    await post("k2");
    await post("k1", undefined, "/bare");
    expect(sends).toHaveLength(3);
  });
});

describe("a request whose answer was never recorded", () => {
  it("is 409 idempotency_pending on a retry and is never sent again: it died before its answer", async () => {
    store.rows.set("POST /items/{id}/reply k", { hash: requestHash({ method: "POST", path: "/items/1/reply", query: {}, body: { text: "hi" } }), answer: null });
    const retry = await post("k");
    expect([retry.status, await retry.json()]).toMatchObject([409, { error: "idempotency_pending" }]);
    expect(sends).toHaveLength(0);
  });

  it("stays pending after a 500, a 502 and a 499: it may have been sent", async () => {
    for (const status of [500, 502, 499]) {
      store = new FakeStore();
      sends = [];
      answer = () => new Response("{}", { status, headers: { "content-type": "application/json" } });
      await post("k");
      expect((await post("k")).status, `after a ${status}`).toBe(409);
      expect(sends, `after a ${status}`).toHaveLength(1);
    }
  });

  it("stays pending when the handler throws, and when the answer could not be recorded, which the first caller still gets", async () => {
    answer = () => Promise.reject(new Error("boom"));
    expect((await post("a")).status).toBe(500);
    expect(await (await post("a")).json()).toMatchObject({ error: "idempotency_pending" });
    answer = () => Response.json({ id: "m2" }, { status: 201 });
    store.failRecord = true;
    expect((await post("b")).status).toBe(201);
    expect(await (await post("b")).json()).toMatchObject({ error: "idempotency_pending" });
    expect(sends).toHaveLength(2);
  });

  it("is free again after a refusal that did nothing", async () => {
    for (const status of [400, 404, 409, 422, 429, 503]) {
      answer = () => new Response("{}", { status });
      await post(`k${status}`);
      answer = () => Response.json({}, { status: 201 });
      expect((await post(`k${status}`)).status).toBe(201);
    }
  });

  it("is free after any failure on a route that only writes rows", async () => {
    const app = new Hono();
    app.onError((_error, c) => c.json({ error: "internal", message: "m" }, 500));
    let fail = true;
    app.post("/x", idempotent(store, "POST /x", { sends: false }), (c) => {
      if (fail) throw new Error("rolled back");
      return c.json({}, 201);
    });
    const go = () => app.request("/x", { method: "POST", headers: { "idempotency-key": "k" } });
    expect((await go()).status).toBe(500);
    fail = false;
    expect((await go()).status).toBe(201);
  });
});

describe("the header", () => {
  it("is 428 precondition_required where it is required, and not needed where it is not", async () => {
    expect([(await post(null)).status, sends.length]).toEqual([428, 0]);
    expect((await post(null, { text: "hi" }, "/items/1/reply", false)).status).toBe(201);
    expect(store.rows.size).toBe(0);
  });
  it("is 1 to 200 characters", async () => {
    expect((await post("")).status).toBe(400);
    expect((await post("x".repeat(201))).status).toBe(400);
    expect((await post("x".repeat(200))).status).toBe(201);
  });
  it("takes no key for a body that is not JSON: the route refuses it", async () => {
    await Promise.resolve(post("k", "not json")).catch(() => {});
    expect(store.rows.size).toBe(0);
  });
});
