// The v2.2 diagram's plan objects: Criterion, Scenario, PlanStep and Plan. Every v2 field is optional or
// filled by a normaliser, so a plan gate payload or case list written before v2.2 still parses.
import { z } from "zod";

import { FIGMA_NODE_ID } from "../design/design.ts";
import type { Slice } from "../stage/stage.ts";

/** Ids kept across an edit: a text that was in the list keeps its id, a new text takes the next free `C<n>`. */
export function reviseCriteria(previous: readonly Criterion[], texts: readonly string[], floor = 0): Criterion[] {
  const taken = new Set<string>();
  const kept = texts.map((text) => {
    const same = previous.find((c) => c.text === text && !taken.has(c.id));
    if (same) taken.add(same.id);
    return same ?? null;
  });
  // The next id is past every id ever handed out: the Plan's high-water mark (`floor`), and any id in hand. A retired id is never reused.
  let next = previous.reduce((max, c) => Math.max(max, Number(/^C(\d+)$/.exec(c.id)?.[1] ?? 0)), floor);
  return texts.map((text, i) => kept[i] ?? { id: `C${++next}`, text });
}

/** One acceptance criterion with a stable id (`C1`...), the handle scenarios refer to. */
export const Criterion = z.object({ id: z.string(), text: z.string() });
export type Criterion = z.infer<typeof Criterion>;

/** Ids `C1`... by position, so the same list always gets the same ids. A list of criteria already
 *  carrying ids passes through. */
export function criteriaOf(criteria: readonly (string | Criterion)[]): Criterion[] {
  return criteria.map((c, i) => (typeof c === "string" ? { id: `C${i + 1}`, text: c } : c));
}

export const ScenarioType = z.enum(["happy", "edge", "failure"]);
export type ScenarioType = z.infer<typeof ScenarioType>;
export const ScenarioLayer = z.enum(["unit", "integration", "e2e"]);
export type ScenarioLayer = z.infer<typeof ScenarioLayer>;

/** The diagram's Scenario. `title`, `criterion` and `approach` are today's TestCase fields; the rest is
 *  v2 and optional, so a v1 case is a valid scenario on the wire. */
export const Scenario = z.object({
  title: z.string(),
  criterion: z.string().nullable(),
  /** Free text: what to check, and the repo's own command when one applies. */
  approach: z.string(),
  id: z.string().optional(),
  criterion_ref: z.string().nullable().optional(),
  type: ScenarioType.optional(),
  given: z.string().nullable().optional(),
  when: z.string().nullable().optional(),
  then: z.string().nullable().optional(),
  data_needs: z.array(z.string()).optional(),
  layer: ScenarioLayer.nullable().optional(),
  version: z.number().int().optional(),
  /** The spec frame this scenario checks, by Figma node id (RFC 0013); the machine drops one the spec does not name. */
  frame_ref: z.string().regex(FIGMA_NODE_ID).nullable().optional(),
});
export type Scenario = z.infer<typeof Scenario>;

/** A scenario as the designer writes it: the criterion it proves by id, its type, given/when/then, the data it needs and the layer that proves it. */
export const AnswerScenario = z.object({
  criterion_ref: z.string(),
  type: ScenarioType,
  given: z.string(),
  when: z.string(),
  then: z.string(),
  data_needs: z.array(z.string()).optional(),
  layer: ScenarioLayer,
  /** The spec frame this scenario checks, by Figma node id (RFC 0013). */
  frame_ref: z.string().regex(FIGMA_NODE_ID).optional(),
  /** The id of the earlier scenario this one takes the place of (in a narrow test change, the locked one). The machine reads it and numbers nothing from it. */
  replaces: z.string().optional(),
});
export type AnswerScenario = z.infer<typeof AnswerScenario>;

/** A scenario as the line a later stage reads: given/when/then when it has all three, else its approach (a v1 case). */
export function scenarioText(s: { approach: string; given?: string | null; when?: string | null; then?: string | null }): string {
  return s.given && s.when && s.then ? `given ${s.given}, when ${s.when}, then ${s.then}` : s.approach;
}

const TITLE_MAX = 120;
/** The longest a step's description or a `done_when` line may be, and a scenario's given, when, then and data need. */
const STEP_TEXT_MAX = 500;
const SCENARIO_TEXT_MAX = 300;

/** The designer's scenarios as the scenarios the machine stores: `S1`... by position, the criterion's text by its ref (an unknown ref ties to nothing),
 *  a title from `then` (told apart by the id when another scenario has it) for the places that key on one, an approach that says the scenario in
 *  full, and the designer round as `version`. With `previous` (the scenarios of the plan approved before a re-plan), a scenario whose `when` and
 *  `then` are the same keeps its id and a new one takes the next number after them: ids that moved with a re-plan's inserted scenario left a
 *  tests commit tagged under the old numbers checking out against the wrong scenarios. Pure. */
export function scenariosOfAnswer(answer: readonly AnswerScenario[], criteria: readonly Criterion[], version: number, previous: readonly Pick<Scenario, "id" | "when" | "then">[] = []): Scenario[] {
  const seen = new Map<string, number>();
  const keyOf = (when: string | null | undefined, then: string | null | undefined) => `${(when ?? "").toLowerCase().replace(/\s+/g, " ").trim()}\u0000${(then ?? "").toLowerCase().replace(/\s+/g, " ").trim()}`;
  const before = new Map<string, string>();
  let top = 0;
  for (const p of previous) {
    const n = /^S(\d+)$/.exec(p.id ?? "")?.[1];
    if (!n) continue;
    top = Math.max(top, Number(n));
    if (p.when || p.then) before.set(keyOf(p.when, p.then), p.id!);
  }
  const used = new Set<string>();
  const ids = answer.map((a) => {
    const kept = before.get(keyOf(oneLine(a.when, SCENARIO_TEXT_MAX), oneLine(a.then, SCENARIO_TEXT_MAX)));
    if (kept && !used.has(kept)) {
      used.add(kept);
      return kept;
    }
    return null;
  });
  return answer.map((a, i) => {
    let id = ids[i];
    if (!id) {
      do id = `S${++top}`;
      while (used.has(id));
      used.add(id);
    }
    const criterion = criteria.find((c) => c.id === a.criterion_ref) ?? null;
    const given = oneLine(a.given, SCENARIO_TEXT_MAX);
    const when = oneLine(a.when, SCENARIO_TEXT_MAX);
    const then = oneLine(a.then, SCENARIO_TEXT_MAX);
    const base = then.slice(0, TITLE_MAX) || id;
    seen.set(base, (seen.get(base) ?? 0) + 1);
    return {
      id,
      title: seen.get(base)! > 1 ? `${base} (${id})` : base,
      criterion: criterion?.text ?? null,
      criterion_ref: criterion?.id ?? null,
      type: a.type,
      given,
      when,
      then,
      approach: `Given ${given}, when ${when}, then ${then} (${a.layer})`,
      data_needs: (a.data_needs ?? []).map((need) => oneLine(need, SCENARIO_TEXT_MAX)),
      layer: a.layer,
      version,
      ...(a.frame_ref ? { frame_ref: a.frame_ref } : {}),
    };
  });
}

/** A v1 case becomes a v2 scenario: `id` from its position, `criterion_ref` by matching the criterion
 *  text to a criterion id, type `happy`, layer and given/when/then null. A scenario that has an id
 *  passes through. Pure. */
export function scenarioOf(testCase: Scenario, index: number, criteria: readonly Criterion[]): Scenario {
  if (testCase.id !== undefined) return testCase;
  const ref = testCase.criterion === null ? null : (criteria.find((c) => c.text === testCase.criterion)?.id ?? null);
  return {
    ...testCase,
    id: `S${index + 1}`,
    criterion_ref: ref,
    type: testCase.type ?? "happy",
    given: testCase.given ?? null,
    when: testCase.when ?? null,
    then: testCase.then ?? null,
    data_needs: testCase.data_needs ?? [],
    layer: testCase.layer ?? null,
    version: testCase.version ?? 2,
  };
}

/** The diagram's plan step: today's slice plus an id, a description, `files` (the slice's touchpoints)
 *  and `done_when` (its acceptance). */
export const PlanStep = z.object({
  title: z.string(),
  est_loc: z.number().int(),
  touchpoints: z.array(z.string()),
  acceptance: z.array(z.string()),
  id: z.string().optional(),
  description: z.string().optional(),
  files: z.array(z.string()).optional(),
  /** The files of `files` the step creates: planned, but absent from the code map. */
  new_files: z.array(z.string()).optional(),
  /** Paths the planner named that were not plain repo-relative paths (a glob, an absolute path, `..`): dropped from `files`, kept by name for the plan check. */
  dropped_files: z.array(z.string()).optional(),
  done_when: z.array(z.string()).optional(),
  /** The numbers (1, 2, ...) of earlier steps this one needs finished first (RFC 0014). Absent: the planner did not say; [] : it needs none. */
  needs: z.array(z.number().int().min(1)).optional(),
  /** What the planner named in `needs` that is not an earlier step (the step's own number, a later one, one that does not exist): dropped from `needs`, kept for the plan check. */
  dropped_needs: z.array(z.number().int().min(1)).optional(),
});
export type PlanStep = z.infer<typeof PlanStep>;

/** Text a model wrote, made one line and cut: whitespace (newlines included) collapsed, then at most `max` characters. */
export const oneLine = (text: string, max: number): string => text.replace(/\s+/g, " ").trim().slice(0, max);

const GLOB_CHARACTER = /[*?{}]/;

/** A path a model named that the machine may treat as one file: relative to the repo, no `*`, `?`, `{` or `}` (brackets and parentheses are ordinary in real paths and read literally), no `..`, no NUL, no control character,
 *  not absolute (POSIX, drive or UNC), at most 300 characters. Anything else is dropped where it came in, never matched or opened. */
export function isPlainRepoPath(path: string): boolean {
  if (path.length === 0 || path.length > 300 || path.trim() !== path || path.trim() === "") return false;
  if (/[\u0000-\u001f\u007f]/.test(path) || GLOB_CHARACTER.test(path) || path.includes("\\")) return false;
  if (path.startsWith("/") || /^[A-Za-z]:/.test(path)) return false;
  return !path.split("/").includes("..");
}

/** A step as the planner writes it: a description, its files (a path, or a path declared `new`), what makes it done and its size. */
export const AnswerStep = z.object({
  description: z.string(),
  title: z.string().optional(),
  files: z.array(z.union([z.string(), z.object({ path: z.string(), new: z.boolean().optional() })])),
  done_when: z.array(z.string()),
  est_loc: z.number().int(),
  needs: z.array(z.number().int().min(1)).optional(),
});
export type AnswerStep = z.infer<typeof AnswerStep>;

/** The planner's steps as plan steps (`files`, `new_files`, `done_when`) that also carry the slice fields (`title`, `touchpoints`, `acceptance`)
 *  Build, the test designer and the scope check read, and as those slices. A step's files are its touchpoints; a path is listed once. Pure. */
export function stepsOfAnswer(answer: readonly AnswerStep[]): { steps: PlanStep[]; slices: Slice[] } {
  const steps = answer.map((a, index): PlanStep => {
    const named = a.files.map((f) => (typeof f === "string" ? { path: f, created: false } : { path: f.path, created: f.new === true }));
    const plain = named.filter((f) => isPlainRepoPath(f.path));
    const dropped = [...new Set(named.filter((f) => !isPlainRepoPath(f.path)).map((f) => oneLine(f.path, 100)))];
    const paths = [...new Set(plain.map((f) => f.path))];
    const created = [...new Set(plain.filter((f) => f.created).map((f) => f.path))];
    const description = oneLine(a.description, STEP_TEXT_MAX);
    const doneWhen = a.done_when.map((line) => oneLine(line, STEP_TEXT_MAX));
    const namedNeeds = [...new Set(a.needs ?? [])];
    const needs = namedNeeds.filter((n) => n < index + 1);
    const droppedNeeds = namedNeeds.filter((n) => n >= index + 1);
    return {
      title: a.title ? oneLine(a.title, STEP_TEXT_MAX) : description, description, est_loc: a.est_loc, files: paths, new_files: created, ...(dropped.length ? { dropped_files: dropped } : {}), done_when: doneWhen, touchpoints: paths, acceptance: doneWhen,
      ...(a.needs ? { needs } : {}), ...(droppedNeeds.length ? { dropped_needs: droppedNeeds } : {}),
    };
  });
  return { steps, slices: steps.map((s) => ({ title: s.title, est_loc: s.est_loc, touchpoints: s.touchpoints, acceptance: s.acceptance, ...(s.needs ? { needs: s.needs } : {}) })) };
}

/** A slice as a plan step: `P1`... by position, `files` from `touchpoints`, `done_when` from `acceptance`. */
export function stepOf(slice: Slice | PlanStep, index: number): PlanStep {
  const step = slice as PlanStep;
  return {
    ...step,
    id: step.id ?? `P${index + 1}`,
    description: step.description ?? step.title,
    files: step.files ?? step.touchpoints,
    done_when: step.done_when ?? step.acceptance,
  };
}

/** The diagram's Plan. */
export const Plan = z.object({
  goal: z.string(),
  steps: z.array(PlanStep),
  acceptance_criteria: z.array(Criterion),
  out_of_scope: z.array(z.string()),
  assumptions: z.array(z.string()),
  rollback: z.string(),
  migration: z.string().optional(),
  flags: z.array(z.string()).optional(),
  version: z.number().int(),
  /** The highest criterion number ever handed out (`C<n>`): an id retired by an edit is never reused, so a scenario tied to it cannot be tied to another criterion. */
  next_criterion: z.number().int().optional(),
});
export type Plan = z.infer<typeof Plan>;

/** Builds the diagram's Plan from today's plan parts. */
export function planOf(parts: {
  brief?: string;
  criteria?: readonly (string | Criterion)[];
  assumptions?: readonly string[];
  slices?: readonly (Slice | PlanStep)[];
  rollback?: string;
  outOfScope?: readonly string[];
  migration?: string;
  flags?: readonly string[];
  /** Rises on every revision (a planner re-run, a person's edit); 2 when not given. */
  version?: number;
}): Plan {
  const plan: Plan = {
    goal: parts.brief ?? "",
    steps: (parts.slices ?? []).map(stepOf),
    acceptance_criteria: criteriaOf(parts.criteria ?? []),
    out_of_scope: [...(parts.outOfScope ?? [])],
    assumptions: [...(parts.assumptions ?? [])],
    rollback: parts.rollback ?? "",
    version: parts.version ?? 2,
    next_criterion: criteriaOf(parts.criteria ?? []).length,
  };
  if (parts.migration !== undefined) plan.migration = parts.migration;
  if (parts.flags !== undefined) plan.flags = [...parts.flags];
  return plan;
}
