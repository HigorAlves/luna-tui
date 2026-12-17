// The API's own description: GET /openapi.json (OpenAPI 3.1, built from every route's schemas) and GET /docs
// (Swagger UI on it). Both are read without the token; every other route keeps the door it had. Every route the
// app serves is in the document, so the description cannot drift from the API.
import { TestPipeline } from "@hardness/testing/pipeline";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { previewOn } from "@hardness/testing/policies";

import { Pipeline } from "@hardness/application/pipeline";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { type ApiAccess, Bus, createApp } from "@hardness/adapters/http";
import { buildAreas, unusedMachine } from "../index.ts";

let db: DataSource;
let pipeline: Pipeline;

beforeAll(async () => {
  db = await freshTestDatabase();
  pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true, policies: previewOn, hasConfig: () => true });
});
afterAll(async () => {
  await db.destroy();
});

const locked: ApiAccess = { host: "127.0.0.1", port: 4317, token: "s3cret" };
const unused = {} as never;
/** Every optional area switched on, so every route is mounted. The handlers never run here: only the routes are read. */
const everything = (access: ApiAccess = locked) =>
  createApp({
    db, pipeline, bus: new Bus(), access,
    repoHealth: async () => [], approveBase: async () => ({ ok: true }), economy: unused, backlog: unused, tickets: unused, compliance: unused,
    stubs: new StubStages(), pulls: unused, prDesk: unused, prTasks: unused, taskDiff: unused, slack: unused, jira: unused, mcp: unused, runs: unused, configProofs: unused, areas: buildAreas(unusedMachine()),
  });

interface OpenApiDocument {
  openapi: string;
  info: { title: string };
  paths: Record<string, Record<string, { tags?: string[]; summary?: string; responses: Record<string, unknown> }>>;
  components?: { securitySchemes?: Record<string, { type: string; scheme?: string }> };
  security?: Array<Record<string, string[]>>;
}

const documentOf = async (app = everything()): Promise<OpenApiDocument> => {
  const response = await app.request("/openapi.json");
  expect(response.status).toBe(200);
  return (await response.json()) as OpenApiDocument;
};

describe("GET /openapi.json", () => {
  it("is an OpenAPI 3.1 document, read without the token, that asks for the bearer token on every route", async () => {
    const doc = await documentOf();
    expect(doc.openapi).toBe("3.1.0");
    expect(doc.info.title).toMatch(/Luna/);
    expect(doc.components?.securitySchemes?.bearerAuth).toMatchObject({ type: "http", scheme: "bearer" });
    expect(doc.security).toEqual([{ bearerAuth: [] }]);
  });

  it("describes every route the app serves, with a tag, a summary and a response schema for each status", async () => {
    const app = everything();
    const doc = await documentOf(app);
    const served = app.routes
      .filter((route) => route.method !== "ALL" && !["/openapi.json", "/docs"].includes(route.path))
      .map((route) => `${route.method.toLowerCase()} ${route.path.replace(/:(\w+)/g, "{$1}")}`);
    const documented = Object.entries(doc.paths).flatMap(([path, methods]) => Object.keys(methods).map((method) => `${method} ${path}`));
    expect([...new Set(served)].filter((route) => !documented.includes(route)).sort()).toEqual([]);
    for (const [path, methods] of Object.entries(doc.paths)) {
      for (const [method, op] of Object.entries(methods)) {
        expect(op.tags?.length, `${method} ${path} tags`).toBeGreaterThan(0);
        expect(op.summary, `${method} ${path} summary`).toBeTruthy();
        for (const [status, response] of Object.entries(op.responses)) {
          if (status === "204") continue;
          expect((response as { content?: unknown }).content, `${method} ${path} ${status} content`).toBeDefined();
        }
      }
    }
  });
});

describe("what a client generator reads", () => {
  it("gives every operation a unique operationId, the name a generated client calls it by", async () => {
    const doc = await documentOf();
    const ids = Object.entries(doc.paths).flatMap(([path, methods]) => Object.entries(methods).map(([method, op]) => ({ at: `${method} ${path}`, id: (op as { operationId?: string }).operationId })));
    expect(ids.filter((op) => !op.id).map((op) => op.at)).toEqual([]);
    const seen = new Map<string, string>();
    const duplicated = ids.filter((op) => (seen.has(op.id!) ? true : (seen.set(op.id!, op.at), false))).map((op) => `${op.id}: ${op.at} and ${seen.get(op.id!)}`);
    expect(duplicated).toEqual([]);
    for (const op of ids) expect(op.id, op.at).toMatch(/^[a-z][A-Za-z]+$/);
  });
});
