import { expect, it } from "vitest";
import { z } from "zod";

import { createOpenApiRouter, responseConformance, violations } from "@hardness/adapters/http";

it("answers with a body that breaks the document", async () => {
  const app = createOpenApiRouter();
  app.use(responseConformance(app, (violation) => violations.push(violation)));
  app.openAPIRegistry.registerPath({ method: "get", path: "/probe", responses: { 200: { description: "ok", content: { "application/json": { schema: z.object({ n: z.number() }) } } } } });
  app.get("/probe", (c) => c.json({ n: "one" }, 200));
  expect((await app.request("/probe")).status).toBe(200);
});
