// The `If-Match` header: a bare decimal, required or not, and the 409 that carries the item as it is now.
import { Hono } from "hono";
import { describe, expect, it } from "vitest";

import { StaleSeqError } from "@hardness/domain/tasks";
import { ifMatch, withCurrent } from "../if-match.ts";
import { HttpProblem, problemOf } from "../problem.ts";
import { BadRequest } from "../routes/kit.ts";

const app = new Hono();
app.onError((error, c) => {
  if (error instanceof HttpProblem) return problemOf(c, error);
  return c.json({ error: error instanceof BadRequest ? "invalid_request" : "internal", message: error.message }, error instanceof BadRequest ? 400 : 500);
});
app.patch("/open", (c) => c.json({ seq: ifMatch(c) }));
app.patch("/strict", (c) => c.json({ seq: ifMatch(c, { required: true }) }));
app.patch("/stale", (c) => withCurrent(async () => ({ id: "t", title: "theirs" }), async () => {
  if (c.req.query("how") === "other") throw new Error("boom");
  throw new StaleSeqError("title", 9);
}));
const patch = (path: string, value?: string) => app.request(path, { method: "PATCH", headers: value === undefined ? {} : { "if-match": value } });

describe("If-Match", () => {
  it("is a sequence number, null without one where it is optional", async () => {
    expect(await (await patch("/open", "4182")).json()).toEqual({ seq: 4182 });
    expect(await (await patch("/open")).json()).toEqual({ seq: null });
  });
  it("is 428 precondition_required without one where it is required", async () => {
    const response = await patch("/strict");
    expect(response.status).toBe(428);
    expect(await response.json()).toMatchObject({ error: "precondition_required" });
    expect(await (await patch("/strict", "0")).json()).toEqual({ seq: 0 });
  });
  it("refuses a value that is not a bare decimal (400)", async () => {
    for (const value of ['"4182"', "W/4182", "*", "-1", "4.5", "", "99999999999999999999"]) {
      expect((await patch("/open", value)).status, `value ${JSON.stringify(value)}`).toBe(400);
    }
  });
});

describe("a stale edit", () => {
  it("is 409 stale_seq with the item as the server has it now", async () => {
    const response = await patch("/stale");
    expect(response.status).toBe(409);
    expect(await response.json()).toEqual({ error: "stale_seq", message: "title changed after 9", current: { id: "t", title: "theirs" } });
  });
  it("leaves any other failure alone", async () => {
    expect((await patch("/stale?how=other")).status).toBe(500);
  });
});
