// One area on its own, as the app mounts it: its routes, its errors and the app's shapes for a bad request, every answer held to the document.
import type { Context, Hono } from "hono";
import { HTTPException } from "hono/http-exception";
import { ZodError, z } from "zod";

import { responseConformance, violations } from "../adapters/http/openapi/conformance.ts";
import { createOpenApiRouter } from "../adapters/http/openapi/router.ts";
import { BadRequest, fail } from "../adapters/http/routes/kit.ts";

interface AreaLike {
  // biome-ignore lint/suspicious/noExplicitAny: a router of any schema
  routes: Hono<any, any, any>;
  onError?: (error: Error, c: Context) => Response | null;
}

export function areaApp(area: AreaLike) {
  const app = createOpenApiRouter();
  app.use(responseConformance(app, (violation) => violations.push(violation)));
  app.onError((error, c) => {
    const own = area.onError?.(error, c);
    if (own) return own;
    if (error instanceof ZodError) return fail(c, 400, "invalid_request", z.prettifyError(error));
    if (error instanceof BadRequest || error instanceof HTTPException) return fail(c, 400, "invalid_request", error.message);
    return fail(c, 500, "internal", error.message);
  });
  app.route("/", area.routes);
  const send = async (method: string, path: string, body?: unknown, headers: Record<string, string> = {}) => {
    const response = await app.request(path, { method, headers: { ...(body === undefined ? {} : { "content-type": "application/json" }), ...headers }, ...(body === undefined ? {} : { body: JSON.stringify(body) }) });
    const text = await response.text();
    // biome-ignore lint/suspicious/noExplicitAny: a test reads whatever was answered
    return { status: response.status, body: (text === "" ? null : JSON.parse(text)) as any };
  };
  return { app, send, get: (path: string) => send("GET", path) };
}
