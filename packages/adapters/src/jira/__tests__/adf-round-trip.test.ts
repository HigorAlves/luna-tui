import { describe, expect, it } from "vitest";

import { type AdfNode, adfToMarkdown, markdownToAdf } from "../adf.ts";

const t = (text: string, ...marks: NonNullable<AdfNode["marks"]>): AdfNode => ({ type: "text", text, ...(marks.length > 0 ? { marks } : {}) });
const p = (...content: AdfNode[]): AdfNode => ({ type: "paragraph", content });
const item = (...content: AdfNode[]): AdfNode => ({ type: "listItem", content });
const doc = (...content: AdfNode[]) => ({ type: "doc" as const, version: 1 as const, content });
const strong = { type: "strong" };
const em = { type: "em" };

describe("markdown that goes to ADF and comes back the same", () => {
  const samples: Record<string, string> = {
    "paragraphs and a hard break": "One line.\n\nFirst  \nsecond.",
    headings: "# Title\n\n### Part",
    "inline marks": "**bold** _em_ ~~gone~~ `code` and [a link](https://acme.atlassian.net/browse/PLAT-1).",
    "marks inside marks": "**bold with _em_ inside** and [**a bold link**](https://a.example/x)",
    "an address as its own link": "see [https://github.com/o/a/pull/7](https://github.com/o/a/pull/7) for it",
    "nested bullets": "- one\n  - inner\n    - deep\n- two",
    "ordered from a number, with bullets inside": "3. three\n   - a\n   - b\n4. four",
    "an item with two blocks": "- one\n\n  more of it\n- two",
    tasks: "- [ ] open\n- [x] done\n  - [ ] inner",
    "a code block": "```ts\nconst a = [1];\n\n- [ ] not a task\n```",
    "a code block in an item": "- run\n  ```sh\n  make up\n  ```",
    quote: "> said\n>\n> again **twice**",
    "quote with a list": "> - a\n> - b",
    rule: "above\n\n---\n\nbelow",
    table: "| Name | Is |\n| --- | --- |\n| a | **b** |\n| c \\| d | e |",
    "words that are no marks": "snake_case_name, 2 * 3 * 4 and a ~ b",
    "code with a backtick": "``a`b``",
  };
  for (const [name, markdown] of Object.entries(samples)) {
    it(name, () => {
      const adf = markdownToAdf(markdown);
      expect(adfToMarkdown(adf)).toBe(markdown);
      // And the document itself is what it was.
      expect(markdownToAdf(adfToMarkdown(adf))).toEqual(adf);
    });
  }
});

describe("markdownToAdf", () => {
  it("nests lists instead of flattening them, and keeps a loose list one list", () => {
    expect(markdownToAdf("- a\n  - b\n\n1. x\n\n2. y").content).toEqual([
      { type: "bulletList", content: [item(p(t("a")), { type: "bulletList", content: [item(p(t("b")))] })] },
      { type: "orderedList", attrs: { order: 1 }, content: [item(p(t("x"))), item(p(t("y")))] },
    ]);
  });

  it("joins the lines of one paragraph with a space, as markdown does", () => {
    expect(markdownToAdf("a\nb").content).toEqual([p(t("a b"))]);
  });

  it("gives every node a shape Jira takes: no empty text, code with no other mark but a link, and safe link targets only", () => {
    expect(markdownToAdf("").content).toEqual([{ type: "paragraph", content: [] }]);
    expect(markdownToAdf("```\n```").content).toEqual([{ type: "codeBlock", attrs: {}, content: [] }]);
    expect(markdownToAdf("**`x`**").content).toEqual([p(t("x", { type: "code" }))]);
    expect(markdownToAdf("[go](javascript:alert(1))").content).toEqual([p(t("[go](javascript:alert(1))"))]);
    expect(JSON.stringify(markdownToAdf("- \n- [ ] \n# \n> "))).not.toContain('"text":""');
  });

  it("reads a long text of unclosed marks without getting slow", () => {
    const started = Date.now();
    markdownToAdf("_a __b **c ~~d `e [f ".repeat(1_500));
    expect(Date.now() - started).toBeLessThan(3_000);
  });

  it("stops at twenty levels instead of overflowing", () => {
    expect(() => markdownToAdf(`${">".repeat(30_000)} x`)).not.toThrow();
  });

  it("writes a mention by account id, and keeps a backslash escape as the character", () => {
    expect(markdownToAdf("hi [~accountid:5b1] \\*not em\\*").content).toEqual([p(t("hi "), { type: "mention", attrs: { id: "5b1" } }, t(" *not em*"))]);
  });
});

describe("adfToMarkdown", () => {
  it("reads the marks in any order the same way, and keeps their spaces outside", () => {
    expect(adfToMarkdown(doc(p(t("a", { type: "link", attrs: { href: "https://a.example" } }, strong))))).toBe("[**a**](https://a.example)");
    expect(adfToMarkdown(doc(p(t("a ", strong), t("b", em))))).toBe("**a** _b_");
  });

  it("reads mentions, statuses, dates, cards and media as words", () => {
    const line = p({ type: "mention", attrs: { id: "1", text: "@Marta" } }, t(" "), { type: "status", attrs: { text: "BLOCKED" } }, t(" "), { type: "date", attrs: { timestamp: "1764547200000" } });
    expect(adfToMarkdown(doc(line, { type: "blockCard", attrs: { url: "https://a.example" } }, { type: "mediaSingle", content: [] }))).toBe("@Marta BLOCKED 2025-12-01\n\n[https://a.example](https://a.example)\n\n(attachment)");
  });

  it("reads a nested task list and a panel's text, and any string or nothing as it is", () => {
    const tasks = { type: "taskList", content: [{ type: "taskItem", attrs: { state: "DONE" }, content: [t("a")] }, { type: "taskList", content: [{ type: "taskItem", attrs: { state: "TODO" }, content: [t("b")] }] }] };
    expect(adfToMarkdown(doc(tasks, { type: "panel", content: [p(t("note"))] }))).toBe("- [x] a\n  - [ ] b\n\nnote");
    expect(adfToMarkdown("as is")).toBe("as is");
    expect(adfToMarkdown(null)).toBe("");
  });
});
