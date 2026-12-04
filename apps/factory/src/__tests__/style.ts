// The checks of the house writing rules that need no judgment, over every model-facing text file:
// prompts, fragments, roles (role.md and eve.md) and skills. style.test.ts runs them against the
// exceptions in style-exceptions.json. The rules and the glossary come from the pack text review:
// one approved word per concept, and a sentence of 25 words or fewer.
import { existsSync, readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";

/** The longest sentence the rules allow (a sentence that describes; an instruction has 20, which no test can tell apart). */
export const MAX_WORDS = 25;

/** A word the glossary retired, with the approved word and where the check applies. */
export interface RetiredTerm {
  /** The key in style-exceptions.json. */
  id: string;
  /** What to write instead. */
  use: string;
  pattern: RegExp;
  /** Only files whose repository path matches; every file when absent. */
  only?: RegExp;
}

// Prose only: code spans, placeholders and code blocks are removed before a term is matched, so
// `card_search`, `{{task.title}}` and a command in a fence never count.
export const RETIRED: RetiredTerm[] = [
  { id: "task", use: "ticket (the unit of work); `task` stays only in variable names", pattern: /\btasks?\b/gi },
  // reviewing.md names the board cards that a review is linked to, as the renderer's "Linked board cards" section does.
  { id: "card", use: "ticket; `card` only in text about the board (the foreman pack, `card_search`, the linked board cards of a review)", pattern: /(?<!board )\bcards?\b/gi, only: /^(?!.*(foreman|prompts\/reviewing\.md)).*$/ },
  { id: "work item", use: "ticket", pattern: /\bwork items?\b/gi },
  { id: "slice (plan)", use: "step, in plan texts", pattern: /\bslices?\b/gi, only: /prompts\/(plan|plan_fast)\.md$|roles\/(planner|fast-planner)\/|skills\/writing-plans\// },
  { id: "touches", use: "files (of a step)", pattern: /\btouches\b/g, only: /prompts\/(plan|plan_fast)\.md$|roles\/(planner|fast-planner)\/|skills\/writing-plans\// },
  { id: "acceptance criterion", use: "scenario or criterion", pattern: /\bacceptance criteri(on|a)\b|\bACs?\b/g },
  { id: "provided test", use: "scenario test or locked test", pattern: /\bprovided tests?\b/gi },
  { id: "existing test", use: "locked test", pattern: /\bexisting tests?\b/gi },
  { id: "stage name", use: "the pack id in code font (the `implementing` stage); Build, Verify and Evidence are board columns", pattern: /\b(Build|Verify|Evidence)('s)? (stage|step|column|phase)\b|\b(Build|Verify)\b(?= (runs|checks|stage|ran|fails|failed|sends|gives))/g },
  { id: "phase", use: "stage, named by its pack id", pattern: /\bphases?\b/gi },
  { id: "evidence packet", use: "Evidence Pack (two words with capitals)", pattern: /\b(evidence|QA) packets?\b|\bpackets?\b|\b(?!Evidence Pack)[Ee]vidence [Pp]ack\b/g },
  { id: "the harness", use: "the machine", pattern: /\b([Tt]he harness|[Tt]he host|[Oo]rchestrators?|Controller|consumers?)\b/g },
  { id: "the runner", use: "the machine (`the evals runner` stays in eval_judge)", pattern: /\bthe runner\b/gi, only: /^(?!.*eval).*$/ },
  { id: "the user", use: "the person (`user` stays for an end user of the product)", pattern: /\b(your human partner|your person|the manager)\b/gi },
  { id: "subagent", use: "helper; the verb is `ask a helper`", pattern: /\bsub-?agents?\b|\bdispatch(es|ed|ing)?\b/gi },
  { id: "workspace", use: "worktree", pattern: /\bworkspaces?\b|\bthe tree\b/gi },
  // "conflict markers" is git's own name for the lines that a merge leaves.
  { id: "markers", use: "data block", pattern: /(?<!conflict )\bmarkers\b|\bquoted block\b|<\/?data>/gi },
  { id: "caveman", use: "terse (the skill's folder name stays as an identifier)", pattern: /\b[Cc]aveman\b(?!-)/g },
  { id: "goals", use: "goal (one sentence)", pattern: /\bgoals\b/gi },
  // A checkout of the code. The e-commerce checkout of an example ("failed checkouts", "user can checkout") is not one.
  { id: "checkout", use: "worktree", pattern: /\b(?:a|the|this|your|read-only|clean) checkouts?\b/gi },
  { id: "requirement", use: "criterion", pattern: /\brequirements?\b/gi },
  { id: "hand to", use: "ask a helper, or give", pattern: /\bhand(?:s|ed|ing)? (?:it |them |you |this )?to\b/gi },
];

/** Every model-facing text file, as a path from the repository root, sorted. */
export function textFiles(repoRoot: string): string[] {
  const factory = join(repoRoot, "apps", "factory");
  const md = (dir: string, deep: boolean): string[] =>
    !existsSync(dir)
      ? []
      : readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
          const path = join(dir, e.name);
          if (e.isDirectory()) return deep ? md(path, true) : [];
          return e.isFile() && e.name.endsWith(".md") ? [path] : [];
        });
  const roles = join(factory, "roles");
  const roleFiles = existsSync(roles)
    ? readdirSync(roles)
        .filter((r) => statSync(join(roles, r)).isDirectory())
        .flatMap((r) => ["role.md", "eve.md"].map((f) => join(roles, r, f)).filter((f) => existsSync(f)))
    : [];
  return [...md(join(factory, "prompts"), false), ...md(join(factory, "prompts", "fragments"), false), ...roleFiles, ...md(join(factory, "plugin", "skills"), true)]
    .map((f) => relative(repoRoot, f).split("\\").join("/"))
    .sort();
}

/** The prose of a markdown file, one segment per paragraph or list item, with code blocks, code
 *  spans, placeholders and includes taken out. Headings and table rows are left out. */
export function proseSegments(text: string): string[] {
  const body = text
    .replace(/^---\n[\s\S]*?\n---\n/, (head) => head.replace(/^---$/gm, "")) // the frontmatter's description is model-facing; its markers are not
    .replace(/^([ \t]*)(```|~~~)[\s\S]*?^\1\2[^\n]*$/gm, "") // fenced code: the indent is spaces and tabs only, so a blank line before a fence is not part of it
    .replace(/<!--[\s\S]*?-->/g, "");
  const segments: string[] = [];
  let current: string[] = [];
  const flush = () => {
    if (current.length) segments.push(current.join(" "));
    current = [];
  };
  for (const raw of body.split("\n")) {
    const line = raw.trim();
    if (line === "" || /^#{1,6}\s/.test(line) || line.startsWith("|")) {
      flush();
      continue;
    }
    if (/^([-*+]|\d+[.)])\s/.test(line)) flush();
    current.push(line.replace(/^([-*+]|\d+[.)])\s+/, ""));
  }
  flush();
  return segments.map((s) =>
    s
      .replace(/\{\{>[^}]*\}\}/g, " ")
      .replace(/\{\{[^}]*\}\}/g, "X")
      .replace(/``[^`]*``|`[^`\n]*`/g, "CODE")
      .replace(/\s+/g, " ")
      .trim(),
  ).filter(Boolean);
}

/** The sentences of a segment: split after `.`, `!` or `?` when the next word starts like a sentence. */
export const sentences = (segment: string): string[] => segment.split(/(?<=[.!?]["')]?)\s+(?=[A-Z"'(*_]|CODE\b|X\b)/).filter((s) => s.trim() !== "");

/** The words of a sentence: tokens with a letter or a digit in them. */
export const wordCount = (sentence: string): number => sentence.split(/\s+/).filter((t) => /[A-Za-z0-9]/.test(t)).length;

/** The standard sections, as `## ` headings in this order: a prompt's and a role's. A file may add
 *  a section of its own anywhere; it does not rename, drop or reorder these. A helper role also has
 *  `What you are given` and `Output`, which this check does not know of. */
export const PROMPT_SECTIONS = ["Inputs", "Procedure", "Rules", "Answer"] as const;
export const ROLE_SECTIONS = ["Method", "Limits", "When to escalate"] as const;

/** The standard sections a file must have, by its kind: prompts and roles only (not fragments, eve.md or skills). */
export function standardSections(path: string): readonly string[] {
  if (/^apps\/factory\/prompts\/[^/]+\.md$/.test(path)) return PROMPT_SECTIONS;
  if (/^apps\/factory\/roles\/[^/]+\/role\.md$/.test(path)) return ROLE_SECTIONS;
  return [];
}

/** The standard sections that are missing, then those out of order (each by name). */
export function sectionProblems(text: string, standard: readonly string[]): string[] {
  const headings = [...text.matchAll(/^## (.+?)\s*$/gm)].map((m) => m[1]!);
  const missing = standard.filter((s) => !headings.includes(s));
  const present = headings.filter((h) => standard.includes(h));
  const order = standard.filter((s) => present.includes(s));
  const misplaced = present.filter((h, i) => h !== order[i]);
  return [...missing.map((s) => `missing "## ${s}"`), ...(misplaced.length ? [`out of order: ${present.join(", ")} (the order is ${standard.join(", ")})`] : [])];
}

export interface FileReport {
  /** Uses of each retired term, by term id: the matched text. */
  terms: Record<string, string[]>;
  /** The sentences over MAX_WORDS. */
  long: string[];
  /** Standard sections missing or out of order. */
  sections: string[];
}

/** What the checks find in one file, by its path from the repository root. */
export function checkFile(repoRoot: string, path: string): FileReport {
  const text = readFileSync(join(repoRoot, path), "utf8");
  const segments = proseSegments(text);
  const prose = segments.join("\n");
  const terms: Record<string, string[]> = {};
  for (const term of RETIRED) {
    if (term.only && !term.only.test(path)) continue;
    const hits = [...prose.matchAll(term.pattern)].map((m) => m[0]);
    if (hits.length) terms[term.id] = hits;
  }
  const long = segments.flatMap(sentences).filter((s) => wordCount(s) > MAX_WORDS);
  return { terms, long, sections: sectionProblems(text, standardSections(path)) };
}

/** One file's allowance in style-exceptions.json: how many uses of each retired term and how many
 *  long sentences it may still have, each with the reason. A lane that rewrites the file lowers
 *  the numbers and deletes the entry when it reaches zero. */
export interface Allowance {
  count: number;
  reason: string;
}
export interface FileExceptions {
  terms?: Record<string, Allowance>;
  longSentences?: Allowance;
  /** How many section problems (a missing standard section, or one for the wrong order) the file may still have. */
  sections?: Allowance;
}
export type Exceptions = Record<string, FileExceptions>;

/** The text of every string literal in a TypeScript source: quoted strings and template literals,
 *  each `${...}` read as `X` (a template nested in one is a literal of its own). A literal that is
 *  the message of an Error is left out: a person reads it, not a model. Comments are skipped. */
export function sourceStrings(src: string): string[] {
  const out: string[] = [];
  const errorBefore = (at: number): boolean => /\bError\(\s*$/.test(src.slice(Math.max(0, at - 40), at));
  // A template literal from the backtick at `start`; returns the index after its closing backtick.
  const template = (start: number): number => {
    let j = start + 1;
    let text = "";
    while (j < src.length && src[j] !== "`") {
      if (src[j] === "\\") {
        text += src[j + 1] === "n" ? " " : src[j + 1];
        j += 2;
      } else if (src[j] === "$" && src[j + 1] === "{") {
        text += "X";
        j = code(j + 2, true);
      } else text += src[j++];
    }
    if (!errorBefore(start)) out.push(text);
    return j + 1;
  };
  // Code from `j`: to the `}` that closes an interpolation when `nested`, else to the end. Returns the index after it.
  const code = (j: number, nested: boolean): number => {
    let depth = 0;
    while (j < src.length) {
      const c = src[j]!;
      if (c === "/" && src[j + 1] === "/") {
        const end = src.indexOf("\n", j);
        j = end === -1 ? src.length : end;
      } else if (c === "/" && src[j + 1] === "*") j = src.indexOf("*/", j + 2) + 2;
      else if (c === "`") j = template(j);
      else if (c === '"' || c === "'") {
        let k = j + 1;
        let text = "";
        while (k < src.length && src[k] !== c && src[k] !== "\n") {
          if (src[k] === "\\") {
            text += src[k + 1] === "n" ? " " : src[k + 1];
            k += 2;
          } else text += src[k++];
        }
        if (!errorBefore(j)) out.push(text);
        j = k + 1;
      } else {
        if (c === "{") depth++;
        if (c === "}") {
          if (nested && depth === 0) return j + 1;
          depth--;
        }
        j++;
      }
    }
    return j;
  };
  code(0, false);
  return out;
}

/** The machine's own prose in a source file: each string literal with two words in it, code spans and placeholders taken out. */
export function machineProse(src: string): string[] {
  return sourceStrings(src)
    .map((s) => s.replace(/\{\{[^}]*\}\}/g, "X").replace(/`[^`\n]*`/g, "CODE").replace(/\s+/g, " ").trim())
    .filter((s) => /[A-Za-z]{2,} [A-Za-z]{2,}/.test(s));
}
