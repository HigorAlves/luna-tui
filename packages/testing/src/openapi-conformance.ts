// Every test file holds the API's answers to its OpenAPI document (packages/adapters/src/http/openapi/conformance.ts).
// `OPENAPI_CONFORMANCE_REPORT=<file>` appends what was found instead of failing, for an audit of the whole suite.
import { appendFileSync } from "node:fs";
import { afterAll, beforeAll, expect } from "vitest";

// Loaded in the hooks, not at the top: a setup file runs before the test file, and a static import of the
// adapters barrel would load half the adapters before the test's vi.mock calls are in place.
const conformance = () => import("@hardness/adapters/http").then((m) => m.violations);

process.env.MACHINE_OPENAPI_CONFORMANCE = "1";

beforeAll(async () => {
  (await conformance()).length = 0;
});

afterAll(async () => {
  const found = (await conformance()).splice(0);
  const report = process.env.OPENAPI_CONFORMANCE_REPORT;
  if (report) {
    for (const violation of found) appendFileSync(report, `${JSON.stringify({ file: expect.getState().testPath, ...violation })}\n`);
    return;
  }
  expect(found, "answers that break the OpenAPI document").toEqual([]);
});
