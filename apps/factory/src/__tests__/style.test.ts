// The house writing rules that a test can check without judgment, over every prompt, fragment,
// role and skill: no word the glossary retired, no sentence over 25 words, and (prompts and roles)
// the standard sections in the standard order. A file may keep a
// use only through its entry in style-exceptions.json (by path, then by term, with a count and a
// reason). Rewriting a file lowers its counts; an entry that is no longer needed fails, so the list
// only shrinks. Run: `npx vitest run src/__tests__/style.test.ts` in apps/factory.
import { readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import { type Exceptions, MAX_WORDS, PROMPT_SECTIONS, RETIRED, checkFile, machineProse, proseSegments, sectionProblems, sentences, sourceStrings, textFiles, wordCount } from "./style.ts";

const here = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(here, "..", "..", "..", "..");
const EXCEPTIONS: Exceptions = JSON.parse(readFileSync(join(here, "style-exceptions.json"), "utf8"));
const FILES = textFiles(ROOT);
const TERM_IDS = new Set(RETIRED.map((t) => t.id));

describe("the style checks", () => {
  it("count a long sentence and leave code, placeholders and includes out", () => {
    const text = "Run `pnpm --filter @hardness/factory exec vitest run src/a.test.ts --reporter verbose` now. {{> no-secrets}}\n\n```\na very long line of code that has many many words in it and goes on and on and on and on and on\n```\n";
    expect(proseSegments(text)).toEqual(["Run CODE now."]);
    // A blank line before a fence is not its indent: the fence still closes on a bare ``` line, also at the end of the file.
    expect(proseSegments("Before.\n\n```ts\nconst a = 1; // a comment with many words in it\n});\n```")).toEqual(["Before."]);
    const long = Array.from({ length: MAX_WORDS + 1 }, (_, i) => `Word${i}`).join(" ") + ".";
    expect(sentences(`Short one. ${long}`)).toHaveLength(2);
    expect(wordCount(long)).toBe(MAX_WORDS + 1);
  });

  it("find a retired word in prose, not in a code span or a placeholder", () => {
    const tmp = { terms: {} as Record<string, string[]> };
    const prose = proseSegments("The harness runs `task` and {{task.title}}. Ask a subagent.").join("\n");
    for (const term of RETIRED) {
      const hits = [...prose.matchAll(term.pattern)].map((m) => m[0]);
      if (hits.length) tmp.terms[term.id] = hits;
    }
    expect(Object.keys(tmp.terms).sort()).toEqual(["subagent", "the harness"]);
  });

  it("read the string literals of a source, with interpolations as X, and leave out comments and Error messages", () => {
    const src = [
      '// "a comment, not a literal"',
      'const a = "The machine runs it.";',
      "const b = `Run ${pack.id} with ${list.map((x) => `item ${x}`).join(\", \")} now.`;",
      'throw new Error("a person reads this message");',
      "const c = 'single quoted text';",
    ].join("\n");
    expect(sourceStrings(src)).toEqual(["The machine runs it.", "item X", ", ", "Run X with X now.", "single quoted text"]);
    expect(machineProse("const d = `Use \\`git log\\` and {{task.title}} here.`;")).toEqual(["Use CODE and X here."]);
  });

  it("name a missing standard section and one out of order", () => {
    expect(sectionProblems("# T\n## Inputs\n## Procedure\n## Rules\n## Answer\n", PROMPT_SECTIONS)).toEqual([]);
    expect(sectionProblems("# T\n## Inputs\n## Extra\n## Answer\n## Procedure\n", PROMPT_SECTIONS)).toEqual(['missing "## Rules"', "out of order: Inputs, Answer, Procedure (the order is Inputs, Procedure, Rules, Answer)"]);
  });
});

// The machine's own sentences in the renderer reach the model too: the header, the leads before the data blocks and the notes. They keep the
// glossary. The sentence length is not checked here: a literal is often a part of a sentence, joined to others at run time.
describe("the machine's own text in the renderer keeps the glossary", () => {
  for (const path of ["apps/factory/src/core/render/render.ts", "apps/factory/src/core/render/data-block.ts"]) {
    it(path, () => {
      const prose = machineProse(readFileSync(join(ROOT, path), "utf8"));
      expect(prose.length, "the literals were read").toBeGreaterThan(3);
      const problems = RETIRED.filter((t) => !t.only || t.only.test(path)).flatMap((t) => prose.flatMap((p) => [...p.matchAll(t.pattern)].map((m) => `"${t.id}" in: ${p.slice(Math.max(0, m.index! - 40), m.index! + 60)} (write ${t.use})`)));
      expect(problems, problems.join("\n")).toEqual([]);
    });
  }
});

describe("the model-facing text keeps the house rules", () => {
  it("finds the files: prompts, fragments, roles and skills", () => {
    expect(FILES.some((f) => f.startsWith("apps/factory/prompts/fragments/"))).toBe(true);
    expect(FILES.some((f) => f.endsWith("/role.md"))).toBe(true);
    expect(FILES.some((f) => f.includes("/plugin/skills/"))).toBe(true);
  });

  it("has exceptions only for files that exist and terms that the check knows", () => {
    for (const [path, e] of Object.entries(EXCEPTIONS)) {
      expect(FILES, `style-exceptions.json names ${path}, which is not a checked file`).toContain(path);
      for (const id of Object.keys(e.terms ?? {})) expect(TERM_IDS.has(id), `${path}: unknown term "${id}"`).toBe(true);
      for (const a of [...Object.values(e.terms ?? {}), ...(e.longSentences ? [e.longSentences] : []), ...(e.sections ? [e.sections] : [])]) {
        expect(a.count, `${path}: a count is a positive whole number`).toBeGreaterThan(0);
        expect(a.reason.trim(), `${path}: every exception has a reason`).not.toBe("");
      }
    }
  });

  for (const path of FILES) {
    it(path, () => {
      const found = checkFile(ROOT, path);
      const allowed = EXCEPTIONS[path] ?? {};
      const problems: string[] = [];
      for (const term of RETIRED) {
        const hits = found.terms[term.id]?.length ?? 0;
        const max = allowed.terms?.[term.id]?.count ?? 0;
        if (hits > max) problems.push(`"${term.id}" ${hits} time(s) (${[...new Set(found.terms[term.id])].join(", ")}), ${max} allowed: write ${term.use}`);
        else if (max > 0 && hits === 0) problems.push(`"${term.id}" is gone: delete its entry in style-exceptions.json`);
        else if (hits < max) problems.push(`"${term.id}" ${hits} time(s), ${max} allowed: lower its count in style-exceptions.json to ${hits}`);
      }
      const long = found.long.length;
      const maxLong = allowed.longSentences?.count ?? 0;
      if (long > maxLong) problems.push(`${long} sentence(s) over ${MAX_WORDS} words, ${maxLong} allowed:\n${found.long.map((s) => `  (${wordCount(s)}) ${s.slice(0, 160)}`).join("\n")}`);
      else if (maxLong > 0 && long === 0) problems.push("no sentence is too long now: delete longSentences from its entry in style-exceptions.json");
      else if (long < maxLong) problems.push(`${long} sentence(s) over ${MAX_WORDS} words, ${maxLong} allowed: lower longSentences.count in style-exceptions.json to ${long}`);
      const sections = found.sections.length;
      const maxSections = allowed.sections?.count ?? 0;
      if (sections > maxSections) problems.push(`${sections} section problem(s), ${maxSections} allowed: ${found.sections.join("; ")}`);
      else if (maxSections > 0 && sections === 0) problems.push("the standard sections are in place: delete sections from its entry in style-exceptions.json");
      else if (sections < maxSections) problems.push(`${sections} section problem(s), ${maxSections} allowed: lower sections.count in style-exceptions.json to ${sections}`);
      expect(problems, `${path}\n${problems.join("\n")}`).toEqual([]);
    });
  }
});
