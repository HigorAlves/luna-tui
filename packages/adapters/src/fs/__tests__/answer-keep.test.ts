import { mkdtempSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { answerKeep } from "../answer-keep.ts";

describe("the answers kept on the machine's own disk", () => {
  it("returns what was written, also to a keep made later on the same folder (a restart)", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "answer-keep-"));
    await answerKeep(stateDir, "classify").set("k1", { kind: "task" });
    expect(await answerKeep(stateDir, "classify").get("k1")).toEqual({ kind: "task" });
    expect(await answerKeep(stateDir, "classify").get("other")).toBeUndefined();
  });

  it("keeps each name to itself and lives under <state>/answer-keep", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "answer-keep-"));
    await answerKeep(stateDir, "classify").set("k1", 1);
    expect(await answerKeep(stateDir, "other").get("k1")).toBeUndefined();
    expect(readdirSync(stateDir)).toEqual(["answer-keep"]);
  });

  it("removes the oldest entries past the cap", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "answer-keep-"));
    const keep = answerKeep(stateDir, "classify", { cap: 2 });
    for (const k of ["a", "b", "c"]) await keep.set(k, k);
    expect(readdirSync(join(stateDir, "answer-keep", "classify")).length).toBe(2);
  });
});
