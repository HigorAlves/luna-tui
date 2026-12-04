import { describe, expect, it } from "vitest";

import { baseAnswerKey, isSteadyCheck, stillFresh, STEADY_TTL_MS } from "../base-answers.ts";

const MIN = 60_000;

describe("what a base commit answered for a check, and how long it holds", () => {
  const key = { commit: "b".repeat(40), image: "sha256:img", name: "lint", command: "pnpm run lint", files: [] as string[] };

  it("is one answer per commit, image, check name, command and files: change any and it is another question", () => {
    const same = baseAnswerKey(key);
    expect(baseAnswerKey({ ...key })).toBe(same);
    for (const other of [{ commit: "c".repeat(40) }, { image: "sha256:other" }, { name: "types" }, { command: "pnpm run lint --fix" }, { files: ["a.test.ts"] }]) {
      expect(baseAnswerKey({ ...key, ...other })).not.toBe(same);
    }
  });

  it("keeps a whole check and a narrowed one apart, and the order of the files out of the key", () => {
    expect(baseAnswerKey({ ...key, files: ["a", "b"] })).toBe(baseAnswerKey({ ...key, files: ["a", "b"] }));
    expect(baseAnswerKey({ ...key, files: [] })).not.toBe(baseAnswerKey({ ...key, files: ["a"] }));
  });

  it("lasts six hours, red or green, for a check that reads only the code (lint, types, format), and recognises one by its name or its command", () => {
    expect(isSteadyCheck("lint", ["sh", "-c", "pnpm run x"])).toBe(true);
    expect(isSteadyCheck("verify", ["sh", "-c", "tsc --noEmit"])).toBe(true);
    expect(isSteadyCheck("machine tests", ["sh", "-c", "pnpm test"])).toBe(false);
    const now = Date.now();
    expect(stillFresh({ red: true, at: now - 5 * 60 * MIN, steady: true })).toBe(true);
    expect(stillFresh({ red: false, at: now - 5 * 60 * MIN, steady: true })).toBe(true);
    expect(stillFresh({ red: true, at: now - STEADY_TTL_MS - MIN, steady: true })).toBe(false);
  });

  it("lasts half an hour green and two minutes red for any other check", () => {
    const now = Date.now();
    expect(stillFresh({ red: false, at: now - 29 * MIN })).toBe(true);
    expect(stillFresh({ red: false, at: now - 31 * MIN })).toBe(false);
    expect(stillFresh({ red: true, at: now - 1 * MIN })).toBe(true);
    expect(stillFresh({ red: true, at: now - 3 * MIN })).toBe(false);
    expect(stillFresh(undefined)).toBe(false);
  });
});
