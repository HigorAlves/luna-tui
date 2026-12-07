import { describe, expect, it } from "vitest";

import { parseDiff } from "../review-diff.ts";
import { type Decide } from "@application/verify/stages/check-decide.ts";
import { checkDescription, descriptionLine } from "../description-check.ts";

const DIFF = "diff --git a/src/export.ts b/src/export.ts\n--- a/src/export.ts\n+++ b/src/export.ts\n@@ -3,2 +3,4 @@\n ctx\n+const header = 'a,b';\n+rows.join(',');\n ctx2\n";
const files = parseDiff(DIFF);
const BODY = "Adds a CSV export of the rows, with a header line first.";
const answer = (choice: string, confidence: number) => ({ match: { choice, confidence } });
const run = (decide: Decide | null, over: { title?: string; body?: string | null; files?: typeof files } = {}) =>
  checkDescription({ decide }, { title: over.title ?? "Export CSV", body: over.body === undefined ? BODY : over.body, files: over.files ?? files, repoPath: "/r" });

describe("checking the change against the description of the pull request", () => {
  it("asks description_met once, with the title, the description as data, the files and the diff", async () => {
    const asked: Array<{ pack: string; check: Record<string, unknown> }> = [];
    const out = await run((async (pack, check) => (asked.push({ pack, check: check as never }), answer("matches", 0.95))) as Decide);
    expect(asked).toHaveLength(1);
    expect(asked[0]!.pack).toBe("description_met");
    expect(asked[0]!.check).toEqual({ kind: "description", description: { title: "Export CSV", body: BODY, files: [{ path: "src/export.ts", additions: 2, deletions: 0 }], excerpt: files[0]!.text, partial: false } });
    expect(out).toEqual({ result: "matches", findings: [] });
  });

  it("makes a confident miss a question on the first added line: the description says more than the diff shows", async () => {
    const out = await run((async () => answer("missing", 0.9)) as Decide);
    expect(out.result).toBe("missing");
    expect(out.findings).toEqual([{ path: "src/export.ts", line: 4, severity: "question", title: "The diff does not show all that the description says", body: "The description of this pull request names a change that the diff does not show. Is it in another pull request, or is the description out of date?", confidence: 0.9 }]);
  });

  it("makes a confident undeclared change a question too: the diff does more than the description says", async () => {
    const out = await run((async () => answer("undeclared", 0.85)) as Decide);
    expect(out.result).toBe("undeclared");
    expect(out.findings).toMatchObject([{ path: "src/export.ts", line: 4, severity: "question", title: "The diff changes more than the description says", confidence: 0.85 }]);
    expect(out.findings[0]!.body).toBe("The diff makes a change of its own that the description of this pull request does not mention. Is it meant to be part of this pull request?");
  });

  it("makes no finding of an answer it is not sure of, or of no answer", async () => {
    expect(await run((async () => answer("missing", 0.5)) as Decide)).toEqual({ result: "unsure", findings: [] });
    expect(await run(null)).toEqual({ result: "unchecked", findings: [] });
    expect(await run((async () => { throw new Error("no engine"); }) as Decide)).toEqual({ result: "unchecked", findings: [] });
  });

  it("asks nothing of a pull request with no description, and suggests one", async () => {
    let asked = 0;
    const decide = (async () => (asked++, answer("matches", 0.95))) as Decide;
    for (const body of [null, "", "   \n", "wip"]) {
      const out = await run(decide, { body });
      expect(out.result).toBe("none");
      expect(out.findings).toEqual([{ path: "src/export.ts", line: 4, severity: "suggestion", title: "The pull request has no description", body: "Say what this pull request changes and why, so a reviewer can check the change against it.", confidence: 1 }]);
    }
    expect(asked).toBe(0);
  });

  it("caps a long description, and makes no finding when the diff has no added line to carry one", async () => {
    const seen: Array<{ description: { body: string } }> = [];
    await run((async (_p, check) => (seen.push(check as never), answer("matches", 0.95))) as Decide, { body: "x".repeat(5000) });
    expect(seen[0]!.description.body).toHaveLength(3000);
    const removed = parseDiff("diff --git a/a.ts b/a.ts\n--- a/a.ts\n+++ b/a.ts\n@@ -1,2 +1 @@\n-gone\n x\n");
    expect((await run((async () => answer("missing", 0.9)) as Decide, { files: removed })).findings).toEqual([]);
  });
});

describe("what the review's body says of the description", () => {
  it("says a mismatch in one sentence, and nothing when it matches or was not checked", () => {
    expect(descriptionLine("missing")).toBe("Description: it names a change that the diff does not show.");
    expect(descriptionLine("undeclared")).toBe("Description: the diff changes more than it says.");
    expect(descriptionLine("none")).toBe("Description: the pull request has none.");
    for (const quiet of ["matches", "unsure", "unchecked", undefined] as const) expect(descriptionLine(quiet)).toBe("");
  });
});
