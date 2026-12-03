// The document is built with every area on. These tests read what could be mounted (every route definition in the code, every area in
// bootstrap/areas) and hold the document to it: an area that is not passed to full-document.ts, or a route no area mounts, fails here.
import { readdirSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import { AREAS, buildAreas, openApiParts, unusedMachine } from "../index.ts";
import { fullOpenApiDocument } from "@hardness/adapters/http";

const HERE = fileURLToPath(new URL("../../../../../../packages/adapters/src/http", import.meta.url));
const definitionFiles = readdirSync(HERE, { recursive: true, encoding: "utf8" }).filter((file) => file.endsWith(".openapi.ts"));

interface RouteDefinition {
  method: string;
  path: string;
  operationId?: string;
}
const isRoute = (value: unknown): value is RouteDefinition =>
  typeof value === "object" && value !== null && typeof (value as RouteDefinition).method === "string" && typeof (value as RouteDefinition).path === "string" && "responses" in value;

async function definedRoutes(): Promise<string[]> {
  const found: string[] = [];
  for (const file of definitionFiles) {
    const module = (await import(join(HERE, file))) as Record<string, unknown>;
    for (const value of Object.values(module)) if (isRoute(value)) found.push(`${value.method} ${value.path}`);
  }
  return found.sort();
}

const documented = async (): Promise<string[]> => {
  const { paths } = (await fullOpenApiDocument(openApiParts())) as { paths: Record<string, Record<string, unknown>> };
  return Object.entries(paths).flatMap(([path, methods]) => Object.keys(methods).map((method) => `${method} ${path}`));
};

describe("the full OpenAPI document", () => {
  it("has every route the code defines: no area is left out of it", async () => {
    const defined = await definedRoutes();
    expect(defined.length).toBeGreaterThan(100);
    const inDocument = await documented();
    expect(defined.filter((route) => !inDocument.includes(route))).toEqual([]);
  });

  it("has the routes of every area in bootstrap/areas", async () => {
    const inDocument = await documented();
    for (const area of buildAreas(unusedMachine())) {
      const served = (area.routes?.routes ?? []).filter((route) => route.method !== "ALL").map((route) => `${route.method.toLowerCase()} ${route.path.replace(/:(\w+)/g, "{$1}")}`);
      expect(served.filter((route) => !inDocument.includes(route)), area.id).toEqual([]);
    }
  });

  it("names each area once", () => {
    const ids = buildAreas(unusedMachine()).map((area) => area.id);
    expect(ids).toHaveLength(AREAS.length);
    expect(new Set(ids).size).toBe(ids.length);
  });
});
