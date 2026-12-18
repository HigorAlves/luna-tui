// The door of the API's description and of every route's schema: /docs is read without the token, nothing else is, and a body that breaks a route's
// schema is the machine's own 400. The conformance check that the machine's tests run must bite.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { type ApiAccess, createApp } from "../app.ts";
import { Bus } from "../bus.ts";
import { responseConformance } from "../openapi/conformance.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { jsonContent } from "../openapi/schemas.ts";

let db: DataSource;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});

const locked: ApiAccess = { host: "127.0.0.1", port: 4317, token: "s3cret" };
const app = (access: ApiAccess = locked) => createApp({ db, pipeline: new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, hasConfig: () => true }), bus: new Bus(), access });

describe("GET /docs", () => {
  it("is Swagger UI on /openapi.json, read without the token", async () => {
    const response = await app().request("/docs");
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toMatch(/text\/html/);
    const html = await response.text();
    expect(html).toMatch(/swagger-ui/i);
    expect(html).toContain("/openapi.json");
  });
});

describe("the door with the docs open", () => {
  it("still asks every other route for the token", async () => {
    expect((await app().request("/health")).status).toBe(401);
    expect((await app().request("/tasks")).status).toBe(401);
    expect((await app().request("/health", { headers: { authorization: "Bearer s3cret" } })).status).toBe(200);
  });

  it("lets the docs page call the API from the port Docker publishes it on, with the token, and still refuses any other page", async () => {
    const published = app({ ...locked, host: "0.0.0.0", publicPort: 4318 });
    const fromDocs = await published.request("/health", { headers: { origin: "http://127.0.0.1:4318", authorization: "Bearer s3cret" } });
    expect(fromDocs.status).toBe(200);
    const elsewhere = await published.request("/health", { headers: { origin: "https://evil.example", authorization: "Bearer s3cret" } });
    expect(elsewhere.status).toBe(403);
    const noToken = await published.request("/health", { headers: { origin: "http://127.0.0.1:4318" } });
    expect(noToken.status).toBe(401);
  });
});

describe("a route's schema at the door", () => {
  const auth = { authorization: "Bearer s3cret", "content-type": "application/json" };
  it("answers a body that breaks the route's schema with the machine's own 400 invalid_request, not the library's", async () => {
    const response = await app().request("/slots", { method: "PATCH", headers: auth, body: JSON.stringify({ max: 0 }) });
    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({ error: "invalid_request", message: expect.stringContaining("max") });
  });

  it("answers a body that is not JSON, or no body, with 400 invalid_request", async () => {
    const broken = await app().request("/slots", { method: "PATCH", headers: auth, body: "{" });
    expect(broken.status).toBe(400);
    expect(await broken.json()).toMatchObject({ error: "invalid_request" });
    const none = await app().request("/slots", { method: "PATCH", headers: { authorization: "Bearer s3cret" } });
    expect(none.status).toBe(400);
    expect(await none.json()).toMatchObject({ error: "invalid_request" });
  });
});

describe("the conformance check the tests run (openapi/conformance.ts)", () => {
  it("bites: reports a body that breaks its schema, a status the route does not document, and an undocumented content type; passes a good answer", async () => {
    const { createRoute, z } = await import("@hono/zod-openapi");
    const found: Array<{ route: string; status: number; problem: string }> = [];
    const probe = createOpenApiRouter();
    probe.use(responseConformance(probe, (violation) => found.push(violation)));
    const route = createRoute({ method: "get", path: "/probe/{mode}", operationId: "probe", tags: ["Probe"], summary: "probe", request: { params: z.object({ mode: z.string() }) }, responses: { 200: jsonContent(z.object({ n: z.number() }), "ok") } });
    // Untyped on purpose: the handler answers what the route does not say, which the type checker would refuse.
    probe.openapi(route, ((c: { req: { param: (k: string) => string }; json: (b: unknown, s: number) => Response; text: (b: string) => Response }) => {
      const mode = c.req.param("mode");
      if (mode === "good") return c.json({ n: 1 }, 200);
      if (mode === "body") return c.json({ n: "one" }, 200);
      if (mode === "status") return c.json({ n: 1 }, 418);
      return c.text("plain");
    }) as never);
    for (const mode of ["good", "body", "status", "type"]) await probe.request(`/probe/${mode}`);
    expect(found.map((v) => [v.status, v.problem.split(" ")[0]])).toEqual([
      [200, "✖"],
      [418, "status"],
      [200, "content"],
    ]);
    expect(found.every((v) => v.route === "GET /probe/{mode}")).toBe(true);
  });
});
