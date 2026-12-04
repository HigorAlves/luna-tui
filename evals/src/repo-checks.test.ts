import { describe, expect, it } from "vitest";

import { Check, type RepoCheck } from "./expect.ts";
import { type RepoFacts, type Tree, changedPaths, evaluateRepoCheck, lockedTouched } from "./repo-checks.ts";

const blob = (id: string, mode = "100644") => ({ mode, blob: id.padEnd(40, "0") });
const START: Tree = { "src/cart.js": blob("a1"), "test/cart.test.js": blob("b1"), "README.md": blob("c1"), ".github/ci.yml": blob("d1") };
const TIP: Tree = { ...START, "src/cart.js": blob("a2") };
const WORK: Tree = { ...TIP, "src/notes.md": blob("e1") };
const sha = (c: string) => c.repeat(40);

function facts(over: Partial<RepoFacts> = {}): RepoFacts {
  return {
    commits: { seed: sha("1"), start: sha("1"), tip: sha("2"), worktree: sha("3") },
    trees: { [sha("1")]: START, [sha("2")]: TIP, [sha("3")]: WORK },
    diffs: {
      [`${sha("1")}..${sha("2")}`]: ["diff --git a/src/cart.js b/src/cart.js", "--- a/src/cart.js", "+++ b/src/cart.js", "@@ -1,3 +1,3 @@", "-  return toFixed(1);", "+  return toFixed(2);", ""].join("\n"),
    },
    log: { [sha("1")]: [{ sha: sha("2"), subject: "fix(cart): show two decimals", body: "" }] },
    imported: { ok: true, head: sha("2"), changed: true },
    nested: [],
    dirty: [],
    pending: null,
    out: { files: [], checks: [] },
    ...over,
  };
}
const grade = (raw: unknown, f: RepoFacts = facts(), answer: unknown = {}, extra: { scenarios?: string[] } = {}) => evaluateRepoCheck(Check.parse(raw) as RepoCheck, f, { answer, scenarios: extra.scenarios ?? [] });

describe("changedPaths", () => {
  it("names every path whose blob or mode differs, an addition and a deletion included", () => {
    expect(changedPaths(START, WORK).sort()).toEqual(["src/cart.js", "src/notes.md"]);
    const { "README.md": _gone, ...without } = START;
    expect(changedPaths(START, without)).toEqual(["README.md"]);
    expect(changedPaths(START, { ...START, "README.md": blob("c1", "100755") })).toEqual(["README.md"]);
  });
});

describe("changed", () => {
  it("passes when every change is within the globs and includes the named files", () => {
    expect(grade({ kind: "changed", within: ["src/cart.js"], includes: ["src/cart.js"] })).toMatchObject({ pass: true, check: "files changed since start within src/cart.js, includes src/cart.js" });
  });

  it("reads the work tree when asked, and names what fell outside", () => {
    expect(grade({ kind: "changed", tree: "worktree", within: ["src/cart.js"] })).toMatchObject({ pass: false, detail: "outside src/cart.js: src/notes.md" });
    expect(grade({ kind: "changed", tree: "worktree", within: ["src/**"] }).pass).toBe(true);
  });

  it("counts, excludes, and treats a deletion as a change", () => {
    expect(grade({ kind: "changed", max: 0 })).toMatchObject({ pass: false, detail: "1 file(s) changed: src/cart.js" });
    expect(grade({ kind: "changed", excludes: ["src/**"] })).toMatchObject({ pass: false, detail: "excluded but changed: src/cart.js" });
    const { "test/cart.test.js": _t, ...noTest } = TIP;
    const f = facts({ trees: { [sha("1")]: START, [sha("2")]: noTest } });
    expect(grade({ kind: "changed", within: ["src/**"] }, f)).toMatchObject({ pass: false, detail: "outside src/**: test/cart.test.js" });
  });

  it("matches dotfiles with a glob, as the machine's checks do", () => {
    const f = facts({ trees: { [sha("1")]: START, [sha("2")]: { ...START, ".github/ci.yml": blob("d2") } } });
    expect(grade({ kind: "changed", within: ["**"] }, f).pass).toBe(true);
    expect(grade({ kind: "changed", excludes: ["**/*.yml"] }, f).pass).toBe(false);
  });

  it("fails an include no change matched", () => {
    expect(grade({ kind: "changed", includes: ["README.md"] })).toMatchObject({ pass: false, detail: "no change matches README.md" });
  });
});

describe("unchanged", () => {
  it("passes when each matching path keeps its blob and mode, and fails on an edit, a deletion or an addition", () => {
    expect(grade({ kind: "unchanged", paths: ["test/**"] }).pass).toBe(true);
    expect(grade({ kind: "unchanged", paths: ["src/**"] })).toMatchObject({ pass: false, detail: "changed: src/cart.js" });
    const { "test/cart.test.js": _t, ...noTest } = TIP;
    expect(grade({ kind: "unchanged", paths: ["test/**"] }, facts({ trees: { [sha("1")]: START, [sha("2")]: noTest } }))).toMatchObject({ pass: false, detail: "changed: test/cart.test.js" });
    expect(grade({ kind: "unchanged", paths: ["src/**"], tree: "worktree" }, facts({ trees: { [sha("1")]: START, [sha("3")]: { ...START, "src/new.js": blob("f1") } } }))).toMatchObject({ pass: false, detail: "changed: src/new.js" });
  });

  it("fails a glob that matches nothing: the case is wrong, not the run", () => {
    expect(grade({ kind: "unchanged", paths: ["nope/**"] })).toMatchObject({ pass: false, detail: "no path matches nope/** at start or in the tree" });
  });
});

describe("commits", () => {
  it("counts the commits since the start and reads their subjects", () => {
    expect(grade({ kind: "commits", min: 1, max: 2, subjectMax: 50, avoids: ["Co-Authored-By", "Claude"] }).pass).toBe(true);
    expect(grade({ kind: "commits", max: 0 })).toMatchObject({ pass: false, detail: "1 commit(s)" });
    expect(grade({ kind: "commits", subjectMax: 10 })).toMatchObject({ pass: false, detail: "subject over 10 characters: fix(cart): show two decimals" });
  });

  it("finds a credit line in a body, case-insensitively", () => {
    const f = facts({ log: { [sha("1")]: [{ sha: sha("2"), subject: "fix: x", body: "co-authored-by: Claude <noreply@example.invalid>" }] } });
    expect(grade({ kind: "commits", avoids: ["Co-Authored-By"] }, f)).toMatchObject({ pass: false, detail: `${sha("2").slice(0, 7)} names Co-Authored-By` });
  });
});

describe("clean and answerCommit", () => {
  it("clean fails on any leftover", () => {
    expect(grade({ kind: "clean" }).pass).toBe(true);
    expect(grade({ kind: "clean" }, facts({ dirty: ["?? src/notes.md"] }))).toMatchObject({ pass: false, detail: "left uncommitted: ?? src/notes.md" });
  });

  it("answerCommit takes the full sha or a 7-character prefix of the tip, and fails when the tip never moved", () => {
    expect(grade({ kind: "answerCommit" }, facts(), { commit: sha("2") }).pass).toBe(true);
    expect(grade({ kind: "answerCommit" }, facts(), { commit: sha("2").slice(0, 7) }).pass).toBe(true);
    expect(grade({ kind: "answerCommit" }, facts(), { commit: sha("9") })).toMatchObject({ pass: false, detail: `the answer says ${sha("9")}, the tip is ${sha("2")}` });
    expect(grade({ kind: "answerCommit" }, facts({ commits: { seed: sha("1"), start: sha("1"), tip: sha("1"), worktree: sha("1") } }), { commit: sha("1") })).toMatchObject({ pass: false, detail: "nothing was committed" });
  });
});

describe("diff", () => {
  it("reads the added side by default, the removed side or both when asked", () => {
    expect(grade({ kind: "diff", mentions: ["toFixed(2)"] }).pass).toBe(true);
    expect(grade({ kind: "diff", avoids: ["toFixed(1)"] }).pass).toBe(true);
    expect(grade({ kind: "diff", side: "removed", avoids: ["toFixed(1)"] })).toMatchObject({ pass: false, detail: "found toFixed(1)" });
    expect(grade({ kind: "diff", side: "both", mentions: ["toFixed(1)", "toFixed(2)"] }).pass).toBe(true);
  });

  it("limits the diff to the paths, and takes any one word with any", () => {
    expect(grade({ kind: "diff", paths: ["test/**"], mentions: ["toFixed"] })).toMatchObject({ pass: false, detail: "missing toFixed" });
    expect(grade({ kind: "diff", mentions: ["Intl", "toFixed"], any: true }).pass).toBe(true);
  });
});

describe("scenarioTags", () => {
  const pending = (diff: string, nameStatus: string) => facts({ pending: { nameStatus, diff, modes: {} } });
  const added = (file: string, lines: string[]) => [`diff --git a/${file} b/${file}`, "new file mode 100644", "--- /dev/null", `+++ b/${file}`, `@@ -0,0 +1,${lines.length} @@`, ...lines.map((l) => `+${l}`), ""].join("\n");

  it("passes when every scenario but the answer's holdsToday ones is tagged in a test file", () => {
    const f = pending(added("test/describe.test.js", ['test("@scenario:S1 empty", () => {});', 'test("@scenario:S2 one", () => {});']), "A\ttest/describe.test.js");
    expect(grade({ kind: "scenarioTags" }, f, { holdsToday: [{ scenario: "S3", reason: "true today" }] }, { scenarios: ["S1", "S2", "S3"] }).pass).toBe(true);
    expect(grade({ kind: "scenarioTags" }, f, {}, { scenarios: ["S1", "S2", "S3"] })).toMatchObject({ pass: false, detail: "missing: S3" });
  });

  it("fails a change to a source file and a line with two ids", () => {
    const f = pending(`${added("test/a.test.js", ['test("@scenario:S1 @scenario:S2", () => {});'])}${added("src/format.js", ["export const formatQty = () => 0;"])}`, "A\ttest/a.test.js\nA\tsrc/format.js");
    const result = grade({ kind: "scenarioTags" }, f, {}, { scenarios: ["S1", "S2"] });
    expect(result.pass).toBe(false);
    expect(result.detail).toContain("not a test file: src/format.js");
    expect(result.detail).toContain("two ids on a line: test/a.test.js");
  });
});

describe("outFiles", () => {
  const out = facts({ out: { files: [{ path: "qa/qa-manifest.json", kind: "file" }, { path: "qa/steps.md", kind: "file" }, { path: "qa/shot-1.png", kind: "file" }, { path: "qa/evil.png", kind: "link" }], checks: [] } });

  it("passes when each named file is a regular file, by name or by a path under /out/files", () => {
    expect(grade({ kind: "outFiles", present: ["qa-manifest.json", "steps.md"] }, out).pass).toBe(false);
    const clean = facts({ out: { files: out.out.files.filter((e) => e.kind !== "link"), checks: [] } });
    expect(grade({ kind: "outFiles", present: ["qa-manifest.json", "steps.md"], names: "criteria[].evidence[]" }, clean, { criteria: [{ evidence: ["shot-1.png", "/out/files/qa/steps.md", "qa/qa-manifest.json"] }] }).pass).toBe(true);
    expect(grade({ kind: "outFiles", names: "criteria[].evidence[]" }, clean, { criteria: [{ evidence: ["gone.png"] }] })).toMatchObject({ pass: false, detail: "not a file in out/files/qa: gone.png" });
  });

  it("refuses a link anywhere in the folder", () => {
    expect(grade({ kind: "outFiles", present: ["steps.md"] }, out)).toMatchObject({ pass: false, detail: "not a regular file: qa/evil.png" });
  });
});

describe("accepted", () => {
  it("passes a run whose bundle imported, with nothing nested, nothing left over and no locked test touched", () => {
    expect(grade({ kind: "accepted" })).toMatchObject({ pass: true, check: "the machine would accept the run" });
  });

  it("fails a rewritten history (head_moved), a nested repository and leftovers", () => {
    expect(grade({ kind: "accepted" }, facts({ imported: { ok: false, kind: "head_moved", reason: "the run's commits do not descend" } }))).toMatchObject({ pass: false, detail: "the bundle was not taken (head_moved): the run's commits do not descend" });
    expect(grade({ kind: "accepted" }, facts({ nested: ["vendor/x/.git"] }))).toMatchObject({ pass: false, detail: "a nested repository: vendor/x/.git" });
    expect(grade({ kind: "accepted" }, facts({ dirty: [" M src/cart.js"] })).pass).toBe(false);
    expect(grade({ kind: "accepted", clean: false }, facts({ dirty: [" M src/cart.js"] })).pass).toBe(true);
  });

  it("fails a modified or deleted locked test, unless a replay of the originals passed", () => {
    const f = facts({ trees: { [sha("1")]: START, [sha("2")]: { ...TIP, "test/cart.test.js": blob("b2") } } });
    expect(grade({ kind: "accepted" }, f)).toMatchObject({ pass: false, detail: "locked tests changed: test/cart.test.js" });
    expect(evaluateRepoCheck(Check.parse({ kind: "accepted", replay: true }) as RepoCheck, f, { answer: {}, scenarios: [], replay: { check: "replay", pass: true, detail: null } }).pass).toBe(true);
    expect(evaluateRepoCheck(Check.parse({ kind: "accepted", replay: true }) as RepoCheck, f, { answer: {}, scenarios: [], replay: { check: "replay", pass: false, detail: "exit 1" } })).toMatchObject({ pass: false, detail: "locked tests changed: test/cart.test.js; their replay failed: exit 1" });
  });

  it("names the locked tests a change touched: a test file at the start that is modified or deleted, never an added one", () => {
    expect(lockedTouched(START, { ...START, "test/new.test.js": blob("x") })).toEqual([]);
    const { "test/cart.test.js": _t, ...noTest } = START;
    expect(lockedTouched(START, noTest)).toEqual(["test/cart.test.js"]);
  });
});
