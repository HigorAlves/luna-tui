// Every test file holds the API's answers to its OpenAPI document (packages/adapters/src/http/openapi/conformance.ts).
// `OPENAPI_CONFORMANCE_REPORT=<file>` appends what was found instead of failing, for an audit of the whole suite.
import { appendFileSync } from "node:fs";
import { afterAll, beforeAll, expect } from "vitest";

// The adapters barrel is not imported here, not even in a hook: that costs about 0.2 s a file, and a static import would
// load half the adapters before the test's vi.mock calls are in place. conformance.ts keeps its list on `globalThis`
// under this key; a file that never loads the HTTP layer has no list, so it has nothing to check.
const VIOLATIONS_KEY = Symbol.for("hardness.openapi.violations");
const collected = () => (globalThis as Record<symbol, unknown>)[VIOLATIONS_KEY] as Array<Record<string, unknown>> | undefined;

process.env.MACHINE_OPENAPI_CONFORMANCE = "1";

beforeAll(() => {
  const list = collected();
  if (list) list.length = 0;
});

afterAll(() => {
  const found = collected()?.splice(0) ?? [];
  const report = process.env.OPENAPI_CONFORMANCE_REPORT;
  if (report) {
    for (const violation of found) appendFileSync(report, `${JSON.stringify({ file: expect.getState().testPath, ...violation })}\n`);
    return;
  }
  expect(found, "answers that break the OpenAPI document").toEqual([]);
});
