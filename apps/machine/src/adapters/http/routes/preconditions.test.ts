import { Hono } from "hono";
import { describe, expect, it } from "vitest";

import { Refusal } from "../../../application/refusal.ts";
import { StaleSeqError } from "../../../domain/field-seq.ts";
import { LocalSessionError, NO_RETRIES } from "../../../domain/transition.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { BadRequest } from "./kit.ts";
import { ifMatch, withCurrent } from "../if-match.ts";
import { answerRefusals, requireIfMatch, requireKey } from "./preconditions.ts";

const app = () => {
  const inner = createOpenApiRouter();
  answerRefusals(inner);
  inner.get("/refuse", () => {
    throw new Refusal(409, "id_taken", "taken", { ref: "a" });
  });
  inner.get("/held", () => {
    throw new LocalSessionError({ state: "in_session", retries: NO_RETRIES, resumeTo: null, route: "feature" }, { type: "start" });
  });
  inner.get("/other", () => {
    throw new Error("boom");
  });
  inner.get("/stale", (c) => withCurrent(async () => ({ id: "t" }), async () => { throw new StaleSeqError("title", 4182); }).then(() => c.text("")));
  inner.get("/match", (c) => c.json({ match: ifMatch(c) }));
  inner.get("/must", (c) => c.json({ match: requireIfMatch(c) }));
  inner.post("/key", async (c) => c.json(await requireKey(c)));
  const outer = new Hono();
  outer.use(async (_c, next) => next());
  outer.onError((error, c) => (error instanceof BadRequest ? c.json({ error: "bad", message: error.message }, 400) : c.json({ error: "outer", message: error.message }, 500)));
  outer.route("/", inner);
  return outer;
};
const get = async (path: string, headers: Record<string, string> = {}) => {
  const response = await app().request(path, { headers });
  return { status: response.status, body: await response.json() };
};

describe("a refusal", () => {
  it("is answered with its status, code and fields; any other error goes on to the app's own handler", async () => {
    expect(await get("/refuse")).toEqual({ status: 409, body: { error: "id_taken", message: "taken", ref: "a" } });
    expect(await get("/held")).toMatchObject({ status: 409, body: { error: "local_session" } });
    expect(await get("/other")).toEqual({ status: 500, body: { error: "outer", message: "boom" } });
  });

  it("of a stale edit carries the item as it is now, and names the field", async () => {
    expect(await get("/stale")).toEqual({ status: 409, body: { error: "stale_seq", message: "title changed after 4182", current: { id: "t" } } });
  });
});

describe("preconditions", () => {
  it("reads If-Match as a bare decimal", async () => {
    expect((await get("/match", { "if-match": "4182" })).body).toEqual({ match: 4182 });
    expect((await get("/match")).body).toEqual({ match: null });
    for (const value of ['"4182"', "abc", "-1", "1.5", "*"]) expect((await get("/match", { "if-match": value })).status, value).toBe(400);
    expect(await get("/must")).toMatchObject({ status: 428, body: { error: "precondition_required" } });
  });

  it("requires a key of 1 to 200 characters, and hands over what was sent", async () => {
    const post = (headers: Record<string, string>) => app().request("/key", { method: "POST", body: '{"a":1}', headers: { "content-type": "application/json", ...headers } });
    expect((await post({})).status).toBe(428);
    expect((await post({ "idempotency-key": "x".repeat(201) })).status).toBe(400);
    expect(await (await post({ "idempotency-key": "k" })).json()).toEqual({ key: "k", sent: { a: 1 } });
  });
});
