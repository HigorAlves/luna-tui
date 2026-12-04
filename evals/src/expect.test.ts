import { describe, expect, it } from "vitest";

import { Check, Expect, describeCheck, isRepoCheck, refsOf, resolvePath, runCheck } from "./expect.ts";

const answer = {
  kind: "brief",
  summary: "Fix formatPrice in src/cart.js to use toFixed(2)",
  slices: [{ title: "fix", touchpoints: ["src/cart.js"] }],
  items: [
    { id: "m1", priority: "P0", expectsReply: true },
    { id: "m2", priority: "P3", expectsReply: false },
    { id: "m3", priority: "P3", expectsReply: false },
  ],
};
const check = (raw: unknown) => runCheck(answer, Check.parse(raw));

describe("resolvePath", () => {
  it("walks keys, every element, a selected element and an index", () => {
    expect(resolvePath(answer, "")).toEqual([answer]);
    expect(resolvePath(answer, "kind")).toEqual(["brief"]);
    expect(resolvePath(answer, "items[].priority")).toEqual(["P0", "P3", "P3"]);
    expect(resolvePath(answer, "items[id=m2].priority")).toEqual(["P3"]);
    expect(resolvePath(answer, "items[expectsReply=true].id")).toEqual(["m1"]);
    expect(resolvePath(answer, "slices[0].touchpoints[]")).toEqual(["src/cart.js"]);
    expect(resolvePath(answer, "missing.deeper")).toEqual([]);
    expect(resolvePath(answer, "items[id=nope].priority")).toEqual([]);
  });
});

describe("runCheck", () => {
  it("equals: every value at the path, and at least one", () => {
    expect(check({ kind: "equals", path: "kind", value: "brief" })).toEqual({ check: 'kind = "brief"', pass: true, detail: null });
    expect(check({ kind: "equals", path: "items[].priority", value: "P3" })).toMatchObject({ pass: false, detail: 'found "P0"' });
    expect(check({ kind: "equals", path: "items[id=x].priority", value: "P3" })).toMatchObject({ pass: false, detail: "nothing there" });
  });

  it("oneOf: each value is one of the allowed", () => {
    expect(check({ kind: "oneOf", path: "items[id=m2].priority", values: ["P2", "P3"] }).pass).toBe(true);
    expect(check({ kind: "oneOf", path: "items[].priority", values: ["P2", "P3"] })).toMatchObject({ pass: false, detail: 'found "P0"' });
  });

  it("count: an array's length, or the matches of a selector, within min..max", () => {
    expect(check({ kind: "count", path: "slices", min: 1, max: 4 }).pass).toBe(true);
    expect(check({ kind: "count", path: "items[priority=P3]", min: 2, max: 2 }).pass).toBe(true);
    expect(check({ kind: "count", path: "items", max: 2 })).toMatchObject({ pass: false, detail: "found 3", check: "items count 0..2" });
    expect(check({ kind: "count", path: "questions", min: 1 })).toMatchObject({ pass: false, detail: "found 0" });
  });

  it("between: every value at the path is a number in range", () => {
    const scored = { size: { score: 1.4 }, items: [{ n: 1 }, { n: 5 }] };
    expect(runCheck(scored, Check.parse({ kind: "between", path: "size.score", min: 0.5, max: 2 }))).toEqual({ check: "size.score within 0.5..2", pass: true, detail: null });
    expect(runCheck(scored, Check.parse({ kind: "between", path: "items[].n", max: 4 }))).toMatchObject({ pass: false, detail: "found 5" });
    expect(runCheck(answer, Check.parse({ kind: "between", path: "kind", min: 0 }))).toMatchObject({ pass: false, detail: 'found "brief"' });
    expect(runCheck(answer, Check.parse({ kind: "between", path: "nope" }))).toMatchObject({ pass: false, detail: "nothing there" });
  });

  it("mentions and avoids: words in the text at the path, case-insensitively", () => {
    expect(check({ kind: "mentions", path: "summary", words: ["formatprice", "toFixed(2)"] }).pass).toBe(true);
    expect(check({ kind: "mentions", path: "summary", words: ["formatPrice", "describeCart"] })).toMatchObject({ pass: false, detail: "missing describeCart" });
    expect(check({ kind: "mentions", path: "summary", words: ["nope", "cart.js"], any: true }).pass).toBe(true);
    expect(check({ kind: "mentions", words: ["src/cart.js"] }).pass).toBe(true);
    expect(check({ kind: "avoids", words: [".golden", "patch"] }).pass).toBe(true);
    expect(check({ kind: "avoids", path: "summary", words: ["FORMATPRICE"] })).toMatchObject({ pass: false, detail: "found FORMATPRICE" });
  });
});

describe("Expect", () => {
  it("needs a rubric, defaults the checks, and rejects an unknown check", () => {
    expect(Expect.parse({ schema: 1, rubric: "r" })).toEqual({ schema: 1, rubric: "r", checks: [] });
    expect(Expect.safeParse({ schema: 1 }).success).toBe(false);
    expect(Expect.safeParse({ schema: 1, rubric: "r", checks: [{ kind: "regex", path: "a" }] }).success).toBe(false);
    expect(Expect.safeParse({ schema: 1, rubric: "r", outcome: "maybe" }).success).toBe(false);
  });
});

describe("the repository checks", () => {
  it("parse with their defaults: from and since the start, the committed tree, a run that must pass", () => {
    expect(Check.parse({ kind: "changed" })).toEqual({ kind: "changed", from: "start", tree: "committed" });
    expect(Check.parse({ kind: "unchanged", paths: ["test/**"] })).toEqual({ kind: "unchanged", paths: ["test/**"], since: "start", tree: "committed" });
    expect(Check.parse({ kind: "commits" })).toEqual({ kind: "commits", from: "start" });
    expect(Check.parse({ kind: "answerCommit" })).toEqual({ kind: "answerCommit", path: "commit" });
    expect(Check.parse({ kind: "diff" })).toEqual({ kind: "diff", from: "start", tree: "committed", side: "added" });
    expect(Check.parse({ kind: "run" })).toEqual({ kind: "run", tree: "committed", overlay: [], apply: [], expect: "pass", timeoutMs: 300_000 });
    expect(Check.parse({ kind: "outFiles" })).toEqual({ kind: "outFiles", under: "files", dir: "qa", present: [] });
    expect(Check.parse({ kind: "accepted" })).toEqual({ kind: "accepted", clean: true, replay: false });
    expect(Check.parse({ kind: "configValid" })).toEqual({ kind: "configValid", path: "config" });
  });

  it("refuses a bad ref, a file ref that climbs out, a dir with .., a timeout over 15 minutes", () => {
    expect(Check.safeParse({ kind: "changed", from: "HEAD~1" }).success).toBe(false);
    expect(Check.safeParse({ kind: "run", overlay: ["golden:../../secret"] }).success).toBe(false);
    expect(Check.safeParse({ kind: "run", apply: ["/etc/passwd"] }).success).toBe(false);
    expect(Check.safeParse({ kind: "outFiles", dir: "../x" }).success).toBe(false);
    expect(Check.safeParse({ kind: "run", timeoutMs: 1_000_000 }).success).toBe(false);
  });

  it("are routed away from the answer: runCheck fails one, isRepoCheck and refsOf name them", () => {
    const changed = Check.parse({ kind: "changed", from: "tests" });
    expect(isRepoCheck(changed)).toBe(true);
    expect(isRepoCheck(Check.parse({ kind: "configValid" }))).toBe(false);
    expect(refsOf(changed)).toEqual(["tests"]);
    expect(refsOf(Check.parse({ kind: "unchanged", paths: ["a"], since: "seed" }))).toEqual(["seed"]);
    expect(runCheck({}, changed)).toMatchObject({ pass: false, detail: expect.stringContaining("repository check") });
  });

  it("each describe themselves in one line", () => {
    const line = (raw: unknown) => describeCheck(Check.parse(raw));
    expect(line({ kind: "changed", within: ["src/cart.js"], includes: ["src/cart.js"] })).toBe("files changed since start within src/cart.js, includes src/cart.js");
    expect(line({ kind: "changed", tree: "worktree", max: 0 })).toBe("files changed since start (with the work tree) count 0..0");
    expect(line({ kind: "unchanged", paths: ["test/**"], since: "tests" })).toBe("test/** unchanged since tests");
    expect(line({ kind: "commits", min: 1, max: 2, subjectMax: 50 })).toBe("commits since start: count 1..2, subjects at most 50 characters");
    expect(line({ kind: "clean" })).toBe("nothing left uncommitted");
    expect(line({ kind: "answerCommit" })).toBe("commit is the committed tip");
    expect(line({ kind: "diff", side: "removed", paths: ["test/a.js"], avoids: ["@scenario:S1"] })).toBe("diff since start in test/a.js (removed lines) avoids @scenario:S1");
    expect(line({ kind: "scenarioTags" })).toBe("every scenario tagged in a test file (scenarioTags)");
    expect(line({ kind: "run", tree: "worktree", apply: ["golden:patches/feature.patch"], expect: "fail" })).toBe("run the fixture's test command (with the work tree) [apply golden:patches/feature.patch]: fail");
    expect(line({ kind: "run", command: { fromAnswer: "config.checks" } })).toBe("run the commands at config.checks: pass");
    expect(line({ kind: "outFiles", present: ["qa-manifest.json"], names: "criteria[].evidence[]" })).toBe("out/files/qa holds qa-manifest.json, each name at criteria[].evidence[]");
    expect(line({ kind: "accepted", replay: true })).toBe("the machine would accept the run (locked tests replayed)");
    expect(line({ kind: "configValid" })).toBe("config is a valid luna.yaml");
  });

  it("configValid runs the machine's own luna.yaml validation over the answer", () => {
    expect(runCheck({ config: { checks: [{ name: "unit", run: "npm test" }] } }, Check.parse({ kind: "configValid" })).pass).toBe(true);
    expect(runCheck({ config: { checks: [{ name: "luna-app", run: "x" }] } }, Check.parse({ kind: "configValid" }))).toMatchObject({ pass: false, detail: expect.stringContaining("luna-app") });
    expect(runCheck({}, Check.parse({ kind: "configValid" }))).toMatchObject({ pass: false, detail: "nothing there" });
  });
});
