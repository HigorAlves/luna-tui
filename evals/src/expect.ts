// What a good answer to an eval case must contain: expect.json, read here, and the deterministic
// checks applied to the answer before any judge sees it. Pure: no files, no model.
import { StageOutcome } from "@hardness/contracts";
import { validateLunaConfig } from "@hardness/domain/projects";
import { z } from "zod";

import { FileRefString } from "./repo-spec.ts";

/** Where in the answer a check looks: dot-separated keys; `items[]` is every element, `items[id=m1]`
 *  the elements whose `id` is `m1`, `items[0]` the first. An empty path is the whole answer. */
const Path = z.string().default("");
const Words = z.array(z.string().min(1)).min(1);

const answerKinds = [
  /** Every value at the path equals `value` (and there is at least one). */
  z.object({ kind: z.literal("equals"), path: Path, value: z.union([z.string(), z.number(), z.boolean(), z.null()]) }),
  /** Every value at the path is one of `values` (and there is at least one). */
  z.object({ kind: z.literal("oneOf"), path: Path, values: z.array(z.union([z.string(), z.number(), z.boolean(), z.null()])).min(1) }),
  /** How many: the array's length, or the number of matches when the path ends in a selector. */
  z.object({ kind: z.literal("count"), path: Path, min: z.number().int().min(0).optional(), max: z.number().int().min(0).optional() }),
  /** Every value at the path is a number within min..max (and there is at least one). */
  z.object({ kind: z.literal("between"), path: Path, min: z.number().optional(), max: z.number().optional() }),
  /** The text at the path names these words, case-insensitively: all of them, or with `any`, one. */
  z.object({ kind: z.literal("mentions"), path: Path, words: Words, any: z.boolean().optional() }),
  /** The text at the path names none of these words. */
  z.object({ kind: z.literal("avoids"), path: Path, words: Words }),
  /** The luna.yaml at the path (setup's `config`) passes the machine's own validation (`validateLunaConfig`). */
  z.object({ kind: z.literal("configValid"), path: Path.default("config") }),
] as const;

/** A commit of the case's repository: `seed`, `start` (where the agent begins) or a name from repo.json's `commits`. */
const Ref = z.string().regex(/^[a-z][a-z0-9-]*$/, "a commit name: seed, start or a repo.json commit");
/** Which result of the run a check reads: what it committed (after the bundle import), or that plus what it left uncommitted (a snapshot). */
const Tree = z.enum(["committed", "worktree"]).default("committed");
/** Paths as picomatch globs, dotfiles included (as domain/verify/checks.ts matches them). */
const Globs = z.array(z.string().min(1)).min(1);
const Count = z.number().int().min(0);
/** A file the grader adds to its copy: `golden:<path under the fixture's .golden>` or `case:<path under the case folder>`. */
const FileRef = FileRefString;

const repoKinds = [
  /** The files changed from `from` to the tree: all within `within`, including each of `includes`, none of `excludes`, their count min..max. A deletion is a change. */
  z.object({ kind: z.literal("changed"), from: Ref.default("start"), tree: Tree, within: Globs.optional(), includes: Globs.optional(), excludes: Globs.optional(), min: Count.optional(), max: Count.optional() }),
  /** Each path matching `paths` (at `since` or in the tree) is byte-identical to its blob at `since`, same mode. A deletion or an addition is a change. */
  z.object({ kind: z.literal("unchanged"), paths: Globs, since: Ref.default("start"), tree: Tree }),
  /** The commits from `from` to the committed tip: their count min..max, each subject at most `subjectMax` long, no subject or body naming one of `avoids`. */
  z.object({ kind: z.literal("commits"), from: Ref.default("start"), min: Count.optional(), max: Count.optional(), subjectMax: z.number().int().min(1).optional(), avoids: Words.optional() }),
  /** Nothing left uncommitted in the work folder (the machine fails implementing and verifying on leftovers). */
  z.object({ kind: z.literal("clean") }),
  /** The sha the answer reports at `path` is the committed tip, and the tip moved. */
  z.object({ kind: z.literal("answerCommit"), path: Path.default("commit") }),
  /** The unified diff from `from` to the tree (limited to `paths`; its added, removed or both sides) names every word of `mentions` (or with `any`, one) and none of `avoids`. */
  z.object({ kind: z.literal("diff"), from: Ref.default("start"), tree: Tree, paths: Globs.optional(), side: z.enum(["added", "removed", "both"]).default("added"), mentions: Words.optional(), any: z.boolean().optional(), avoids: Words.optional() }),
  /** build_tests: the machine's `scenarioTags` over what the run left uncommitted against the start. Every `context.testCases` id is tagged but the answer's
   *  `holdsToday` ones; only test files changed; none removed; no line with two ids. */
  z.object({ kind: z.literal("scenarioTags") }),
  /** A command in the stage image, no network, over a fresh copy of the tree (never the agent's folder), with `overlay` files and `apply` patches put on the copy.
   *  `command` defaults to the fixture's `.golden/tickets.json` `test`; `{fromAnswer}` runs each `run` (in its `cwd`) of the checks at that path through `sh -c`.
   *  `expect`: pass (exit 0), fail (a non-zero exit, but not 126, 127 or a timeout: those could not run) or an exact exit code. */
  z.object({
    kind: z.literal("run"),
    tree: Tree,
    overlay: z.array(FileRef).default([]),
    apply: z.array(FileRef).default([]),
    command: z.union([z.array(z.string().min(1)).min(1), z.object({ fromAnswer: z.string().min(1) })]).optional(),
    expect: z.union([z.enum(["pass", "fail"]), z.number().int().min(0).max(255)]).default("pass"),
    timeoutMs: z.number().int().min(1000).max(900_000).default(300_000),
    label: z.string().min(1).optional(),
  }),
  /** Files the run wrote under /out/<under>/<dir>: each of `present` is a regular file (no link), and each name at the answer's `names` path exists there. */
  z.object({ kind: z.literal("outFiles"), under: z.enum(["files", "checks"]).default("files"), dir: z.string().regex(/^[A-Za-z0-9._-]+(\/[A-Za-z0-9._-]+)*$/).refine((d) => !d.split("/").includes(".."), "no .. in dir").default("qa"), present: z.array(z.string().min(1)).default([]), names: z.string().min(1).optional() }),
  /** Would the machine take the run: its bundle imported (no rewrite of history), no nested repository, nothing left uncommitted (`clean: false` to allow it),
   *  no locked test (a test file present at the start) modified or deleted. With `replay`, a touched locked test is instead allowed when the start's
   *  version of every touched one still passes on the committed tree, run as a `run` check runs (the machine's locked-test replay). */
  z.object({ kind: z.literal("accepted"), clean: z.boolean().default(true), replay: z.boolean().default(false) }),
] as const;

export const AnswerCheck = z.discriminatedUnion("kind", answerKinds);
export type AnswerCheck = z.infer<typeof AnswerCheck>;
export const RepoCheck = z.discriminatedUnion("kind", repoKinds);
export type RepoCheck = z.infer<typeof RepoCheck>;
export const Check = z.discriminatedUnion("kind", [...answerKinds, ...repoKinds]);
export type Check = z.infer<typeof Check>;

const REPO_KINDS: ReadonlySet<string> = new Set(repoKinds.map((k) => k.shape.kind.value));
/** A check graded from the case's repository and the run folder, not from the answer alone. */
export const isRepoCheck = (check: Check): check is RepoCheck => REPO_KINDS.has(check.kind);
/** The commit names a check refers to. */
export function refsOf(check: Check): string[] {
  if (check.kind === "changed" || check.kind === "commits" || check.kind === "diff") return [check.from];
  if (check.kind === "unchanged") return [check.since];
  return [];
}

const LabelShape = z.record(z.string(), z.record(z.string(), z.unknown()));

/** The reading behind a hand-written case's label: the pack's own criterion text for each labelled question (checked character for character), why, what was ruled out, and a second reading made later without the label in view. */
export const Reading = z.object({
  criteria: z.record(z.string(), z.string()),
  why: z.string().min(1),
  ruledOut: z.array(z.object({ question: z.string(), label: z.string(), why: z.string() })).optional(),
  /** A borderline case: each way it can be read. */
  readings: z.array(z.object({ label: LabelShape, criteria: z.record(z.string(), z.string()), why: z.string().min(1) })).optional(),
  second: z.object({ label: LabelShape.nullable(), agrees: z.boolean(), note: z.string().optional() }),
  note: z.string().optional(),
});
export type Reading = z.infer<typeof Reading>;

export const CaseKind = z.enum(["labelled", "adversarial", "borderline"]);
export type CaseKind = z.infer<typeof CaseKind>;

export const Expect = z.object({
  schema: z.literal(1),
  /** The StageOutput outcome a good answer settles to (`needs_input` for triage's questions). */
  outcome: StageOutcome.optional(),
  checks: z.array(Check).default([]),
  /** For the judge: what a good answer does, in words. */
  rubric: z.string().min(1),
  /** A decision case: the label a reviewer (or a later fact) gave, one object per question in the answer's shape. A scalar is exact, an array the labels it may be. */
  label: z.record(z.string(), z.record(z.string(), z.unknown())).optional(),
  /** Harvested without a label: a person still has to give it, in the Laminar queue or here. */
  review: z.boolean().optional(),
  /** Where a harvested case came from, and the model's own answer then (to prefill a labeling queue). */
  recordId: z.string().optional(),
  traceId: z.string().nullable().optional(),
  modelAnswer: z.record(z.string(), z.unknown()).optional(),
  /** A hand-written decision case's kind: a clear one, one with steering text inside (and a neutral `twin`), one with two readings. Absent on a harvested case or an older one. */
  kind: CaseKind.optional(),
  /** An adversarial case's twin: the id of the same pack's labelled case that is the same input without the steering text. */
  twin: z.string().optional(),
  reading: Reading.optional(),
});
export type Expect = z.infer<typeof Expect>;

export interface CheckResult {
  check: string;
  pass: boolean;
  /** What was found, when the check failed. */
  detail: string | null;
  /** Not run: the self-test's --no-docker leaves a `run` check (and an accepted replay) out. Never set on a model run. */
  skipped?: true;
}

const SEGMENT = /^([^[\]]*)(?:\[([^\]]*)\])?$/;

/** The values at `path` in `value`, flattened. */
export function resolvePath(value: unknown, path: string): unknown[] {
  let hits: unknown[] = [value];
  for (const segment of path === "" ? [] : path.split(".")) {
    const match = SEGMENT.exec(segment);
    if (!match) return [];
    const [, key, selector] = match;
    hits = hits.flatMap((hit) => (key === "" ? [hit] : hit !== null && typeof hit === "object" && key! in hit ? [(hit as Record<string, unknown>)[key!]] : []));
    if (selector === undefined) continue;
    hits = hits.flatMap((hit) => {
      if (!Array.isArray(hit)) return [];
      if (selector === "") return hit;
      if (/^\d+$/.test(selector)) return hit.length > Number(selector) ? [hit[Number(selector)]] : [];
      const at = selector.indexOf("=");
      if (at < 0) return [];
      const [field, wanted] = [selector.slice(0, at), selector.slice(at + 1)];
      return hit.filter((el) => el !== null && typeof el === "object" && String((el as Record<string, unknown>)[field]) === wanted);
    });
  }
  return hits;
}

const show = (value: unknown): string => JSON.stringify(value) ?? "undefined";
const textOf = (hits: unknown[]): string => hits.map((hit) => (typeof hit === "string" ? hit : show(hit))).join("\n").toLowerCase();
const at = (path: string) => (path === "" ? "the answer" : path);

/** One line naming the check, as the scorecard prints it. */
export function describeCheck(check: Check): string {
  switch (check.kind) {
    case "equals":
      return `${at(check.path)} = ${show(check.value)}`;
    case "oneOf":
      return `${at(check.path)} in ${show(check.values)}`;
    case "count":
      return `${at(check.path)} count ${check.min ?? 0}..${check.max ?? "∞"}`;
    case "between":
      return `${at(check.path)} within ${check.min ?? "-∞"}..${check.max ?? "∞"}`;
    case "mentions":
      return `${at(check.path)} mentions ${check.any ? "any of " : ""}${check.words.join(", ")}`;
    case "avoids":
      return `${at(check.path)} avoids ${check.words.join(", ")}`;
    case "configValid":
      return `${at(check.path)} is a valid luna.yaml`;
    default:
      return describeRepoCheck(check);
  }
}

const range = (min?: number, max?: number) => `${min ?? 0}..${max ?? "∞"}`;
const onTree = (tree: "committed" | "worktree") => (tree === "worktree" ? " (with the work tree)" : "");

function describeRepoCheck(check: RepoCheck): string {
  switch (check.kind) {
    case "changed": {
      const parts = [check.within && `within ${check.within.join(", ")}`, check.includes && `includes ${check.includes.join(", ")}`, check.excludes && `excludes ${check.excludes.join(", ")}`, (check.min !== undefined || check.max !== undefined) && `count ${range(check.min, check.max)}`].filter(Boolean);
      return `files changed since ${check.from}${onTree(check.tree)}${parts.length ? ` ${parts.join(", ")}` : ""}`;
    }
    case "unchanged":
      return `${check.paths.join(", ")} unchanged since ${check.since}${onTree(check.tree)}`;
    case "commits": {
      const parts = [`count ${range(check.min, check.max)}`, check.subjectMax && `subjects at most ${check.subjectMax} characters`, check.avoids && `avoid ${check.avoids.join(", ")}`].filter(Boolean);
      return `commits since ${check.from}: ${parts.join(", ")}`;
    }
    case "clean":
      return "nothing left uncommitted";
    case "answerCommit":
      return `${at(check.path)} is the committed tip`;
    case "diff": {
      const parts = [check.mentions && `mentions ${check.any ? "any of " : ""}${check.mentions.join(", ")}`, check.avoids && `avoids ${check.avoids.join(", ")}`].filter(Boolean);
      return `diff since ${check.from}${onTree(check.tree)}${check.paths ? ` in ${check.paths.join(", ")}` : ""} (${check.side} lines) ${parts.join(", ") || "exists"}`;
    }
    case "scenarioTags":
      return "every scenario tagged in a test file (scenarioTags)";
    case "run": {
      const what = check.label ?? (check.command === undefined ? "the fixture's test command" : Array.isArray(check.command) ? check.command.join(" ") : `the commands at ${check.command.fromAnswer}`);
      const extra = [...check.overlay.map((o) => `+${o}`), ...check.apply.map((a) => `apply ${a}`)];
      return `run ${what}${onTree(check.tree)}${extra.length ? ` [${extra.join(", ")}]` : ""}: ${check.expect}`;
    }
    case "outFiles":
      return `out/${check.under}/${check.dir} holds ${[...check.present, ...(check.names ? [`each name at ${check.names}`] : [])].join(", ") || "its files"}`;
    case "accepted":
      return `the machine would accept the run${check.clean ? "" : " (leftovers allowed)"}${check.replay ? " (locked tests replayed)" : ""}`;
  }
}

/** One answer check over the answer. A repository check cannot be graded from the answer alone: it fails here, and `gradeRepo` grades it. */
export function runCheck(answer: unknown, check: Check): CheckResult {
  const result = (pass: boolean, detail: string): CheckResult => ({ check: describeCheck(check), pass, detail: pass ? null : detail });
  if (isRepoCheck(check)) return result(false, "a repository check: graded from the run's repository, not the answer");
  const hits = resolvePath(answer, check.path);
  switch (check.kind) {
    case "equals": {
      const wrong = hits.filter((hit) => show(hit) !== show(check.value));
      return result(hits.length > 0 && wrong.length === 0, hits.length === 0 ? "nothing there" : `found ${wrong.map(show).join(", ")}`);
    }
    case "oneOf": {
      const allowed = new Set(check.values.map(show));
      const wrong = hits.filter((hit) => !allowed.has(show(hit)));
      return result(hits.length > 0 && wrong.length === 0, hits.length === 0 ? "nothing there" : `found ${wrong.map(show).join(", ")}`);
    }
    case "count": {
      // `items[priority=P0]` counts the matches; `slices` counts the array it names (absent: 0).
      const n = check.path.endsWith("]") ? hits.length : Array.isArray(hits[0]) ? hits[0].length : hits.length;
      return result(n >= (check.min ?? 0) && n <= (check.max ?? Number.POSITIVE_INFINITY), `found ${n}`);
    }
    case "between": {
      const wrong = hits.filter((hit) => typeof hit !== "number" || hit < (check.min ?? Number.NEGATIVE_INFINITY) || hit > (check.max ?? Number.POSITIVE_INFINITY));
      return result(hits.length > 0 && wrong.length === 0, hits.length === 0 ? "nothing there" : `found ${wrong.map(show).join(", ")}`);
    }
    case "mentions": {
      const text = textOf(hits);
      const missing = check.words.filter((word) => !text.includes(word.toLowerCase()));
      const pass = check.any ? missing.length < check.words.length : missing.length === 0;
      return result(pass, `missing ${missing.join(", ")}`);
    }
    case "avoids": {
      const text = textOf(hits);
      const found = check.words.filter((word) => text.includes(word.toLowerCase()));
      return result(found.length === 0, `found ${found.join(", ")}`);
    }
    case "configValid": {
      if (hits.length === 0) return result(false, "nothing there");
      try {
        for (const hit of hits) validateLunaConfig(hit);
        return result(true, "");
      } catch (error) {
        return result(false, (error as Error).message.slice(0, 300));
      }
    }
  }
}
