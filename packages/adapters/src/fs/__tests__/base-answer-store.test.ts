import { existsSync, mkdtempSync, readdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { baseAnswerStore } from "../base-answer-store.ts";

const answer = { red: true, at: Date.now(), output: "src/a.ts:1:1 lint/style\n  × not sorted", steady: true };

describe("the base answers kept on the machine's own disk", () => {
  it("returns what was written, also to a store made later on the same folder (a restart)", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "base-answers-"));
    await baseAnswerStore(stateDir).forRepo("/repos/app").set("k1", answer);
    expect(await baseAnswerStore(stateDir).forRepo("/repos/app").get("k1")).toEqual(answer);
    expect(await baseAnswerStore(stateDir).forRepo("/repos/app").get("other")).toBeUndefined();
  });

  it("keeps each repository's answers to itself, even for the same key", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "base-answers-"));
    const store = baseAnswerStore(stateDir);
    await store.forRepo("/repos/app").set("k1", answer);
    expect(await store.forRepo("/repos/other").get("k1")).toBeUndefined();
    await store.forRepo("/repos/other").set("k1", { red: false, at: 1 });
    expect(await store.forRepo("/repos/app").get("k1")).toEqual(answer);
  });

  it("lives under <state>/base-answers and nowhere a container is given", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "base-answers-"));
    await baseAnswerStore(stateDir).forRepo("/repos/app").set("k1", answer);
    expect(readdirSync(stateDir)).toEqual(["base-answers"]);
  });

  it("reads a damaged or foreign file as no answer, and a folder it cannot write as a store that forgets, never as an error", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "base-answers-"));
    const repo = baseAnswerStore(stateDir).forRepo("/repos/app");
    await repo.set("k1", answer);
    const dir = join(stateDir, "base-answers", readdirSync(join(stateDir, "base-answers"))[0]!);
    for (const file of readdirSync(dir)) writeFileSync(join(dir, file), "{not json");
    expect(await repo.get("k1")).toBeUndefined();
    writeFileSync(join(stateDir, "file"), "x");
    const blocked = baseAnswerStore(join(stateDir, "file")).forRepo("/repos/app");
    await expect(blocked.set("k1", answer)).resolves.toBeUndefined();
    expect(await blocked.get("k1")).toBeUndefined();
  });

  it("holds a bounded number of answers per repository: the oldest go first", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "base-answers-"));
    const repo = baseAnswerStore(stateDir, { cap: 3 }).forRepo("/repos/app");
    for (const n of [1, 2, 3, 4]) {
      await repo.set(`k${n}`, { red: false, at: n });
      await new Promise((r) => setTimeout(r, 15));
    }
    expect(await repo.get("k1")).toBeUndefined();
    expect(await repo.get("k4")).toBeDefined();
    const dir = join(stateDir, "base-answers");
    expect(existsSync(dir)).toBe(true);
    expect(readdirSync(join(dir, readdirSync(dir)[0]!))).toHaveLength(3);
  });
});
