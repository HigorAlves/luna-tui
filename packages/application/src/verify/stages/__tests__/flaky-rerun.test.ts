import { describe, expect, it } from "vitest";

import { rerunFailingFiles } from "../flaky-rerun.ts";

// DISCOVER-300: `@discover/ui#test:unit` failed with every one of its 73 test files passing, on "ReferenceError: window is not defined" after the test
// environment closed. No file was named, so nothing ran again and the card was sent back for a package it does not touch.
const TEARDOWN = [
  "@discover/ui:test:unit: ReferenceError: window is not defined",
  "@discover/ui:test:unit:  Test Files  73 passed (73)",
  " Tasks:    55 successful, 56 total",
  "Failed:    @discover/ui#test:unit",
].join("\n");
const CHECK = ["sh", "-c", "npx turbo run test:unit --concurrency=4"];

describe("rerunFailingFiles on a failed turbo task that names no test file", () => {
  it("runs the failed task again, filtered to its package, and a pass makes it a flake", async () => {
    const ran: string[][] = [];
    const rerun = await rerunFailingFiles({ text: TEARDOWN, argv: CHECK, reach: ["apps/client/src/a.ts"], run: async (argv) => (ran.push(argv), 0) });
    expect(ran).toEqual([["sh", "-c", "npx turbo run test:unit --output-logs=errors-only --filter='@discover/ui'"]]);
    expect(rerun).toMatchObject({ files: ["@discover/ui#test:unit"], passedOn: 1, ran: 1 });
  });

  it("runs it once only, and a second failure leaves the check red as today", async () => {
    let runs = 0;
    const rerun = await rerunFailingFiles({ text: TEARDOWN, argv: CHECK, reach: null, run: async () => (runs++, 1) });
    expect(runs).toBe(1);
    expect(rerun).toMatchObject({ files: ["@discover/ui#test:unit"], passedOn: 0, ran: 1, most: 1 });
  });

  it("still runs named failing files, not the whole task, when the output names them", async () => {
    const ran: string[][] = [];
    const named = `${TEARDOWN}\n@discover/ui:test:unit:  FAIL  src/a.test.ts > x`;
    await rerunFailingFiles({ text: named, argv: CHECK, reach: null, run: async (argv) => (ran.push(argv), 0) });
    expect(ran).toEqual([["sh", "-c", "npx turbo run test:unit --output-logs=errors-only --filter='@discover/ui' -- 'src/a.test.ts'"]]);
  });
});
