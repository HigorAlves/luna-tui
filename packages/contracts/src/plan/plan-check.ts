// The plan check's facts, by script: every criterion has a step whose done-when names it, every step's file is in the code
// map or declared new, the rollback is there. What a script cannot judge (does the plan fit the record, does it suit its
// risk) is the plan_check decision's, so the check never reads the plan's own claims about itself.
import type { Plan, Scenario } from "./plan.ts";
import type { CodeMapAnswer } from "../stage/stage.ts";

export interface PlanFacts {
  ok: boolean;
  /** One line per finding, in the order criteria, files, rollback, scenarios. */
  issues: string[];
  /** Things worth a person's glance that do not fail the plan (RFC 0014: a step reads another step's new file without needing it). */
  notes: string[];
}

const squash = (text: string): string => text.replace(/\s+/g, " ").trim().toLowerCase();
const pathOf = (path: string): string => path.replace(/^(\.\/|\/work\/)/, "");

/** Whether a done-when line names a criterion: it carries the criterion's text (any case or spacing) or its id as a word. */
function names(line: string, criterion: { id: string; text: string }): boolean {
  return squash(line).includes(squash(criterion.text)) || new RegExp(`\\b${criterion.id}\\b`, "i").test(line);
}

/** Why `n` is not an earlier step of step `at` (1-based) in a plan of `total` steps; null when it is one. */
const notEarlier = (n: number, at: number, total: number): string | null => (n === at ? "itself" : n > total ? "not a step of the plan" : n > at ? "a later step" : null);

/** The steps `at` (1-based) needs, directly or through the steps it needs; only earlier steps count. */
function reach(plan: Plan, at: number): Set<number> {
  const seen = new Set<number>();
  const queue = [at];
  for (let next = queue.pop(); next !== undefined; next = queue.pop()) {
    for (const n of plan.steps[next - 1]?.needs ?? []) if (n < next && n >= 1 && !seen.has(n)) (seen.add(n), queue.push(n));
  }
  return seen;
}

/** Whether `line` names `path` as a path of its own: not the tail of a longer path or the start of a longer name. */
const mentions = (line: string, path: string): boolean => new RegExp(`(^|[^\\w./-])${path.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}($|[^\\w/-]|\\.(?!\\w))`, "i").test(line);

export function planFacts(plan: Plan, scenarios: readonly Scenario[], map: CodeMapAnswer | null): PlanFacts {
  const issues: string[] = [];
  const notes: string[] = [];
  const notPlain = "is not a plain repo-relative path";
  for (const criterion of plan.acceptance_criteria) {
    if (!plan.steps.some((step) => (step.done_when ?? step.acceptance).some((line) => names(line, criterion)))) {
      issues.push(`${criterion.id} appears in no step's done_when: ${criterion.text}`);
    }
  }
  for (const dropped of map?.dropped ?? []) issues.push(`the code map named a path that ${notPlain}: ${dropped}`);
  const mapped = map ? new Set(map.files.map((f) => pathOf(f.path))) : null;
  for (const step of plan.steps) {
    const name = step.id ?? step.title;
    for (const dropped of step.dropped_files ?? []) issues.push(`${name} named a path that ${notPlain}: ${dropped}`);
    const at = plan.steps.indexOf(step) + 1;
    for (const n of step.dropped_needs ?? []) issues.push(`${name} needs step ${n}, which is ${notEarlier(n, at, plan.steps.length) ?? "not an earlier step"}: a step needs earlier steps only`);
    for (const n of step.needs ?? []) {
      const why = notEarlier(n, at, plan.steps.length);
      if (why) issues.push(`${name} needs step ${n}, which is ${why}: a step needs earlier steps only`);
    }
    const files = step.files ?? step.touchpoints;
    if (files.length === 0) issues.push(`${name} names no file`);
    const created = new Set((step.new_files ?? []).map(pathOf));
    for (const file of files) {
      const path = pathOf(file);
      if (mapped && !mapped.has(path) && !created.has(path)) issues.push(`${name} touches ${path}, which the code map does not name and the step does not declare new`);
    }
  }
  // A step whose done_when names a file another step creates, without needing that step: it may be built before the file exists.
  plan.steps.forEach((step, index) => {
    if (step.needs === undefined) return;
    const at = index + 1;
    const needed = reach(plan, at);
    const own = new Set([...(step.new_files ?? []), ...(step.files ?? step.touchpoints)].map(pathOf));
    const lines = step.done_when ?? step.acceptance;
    plan.steps.forEach((other, otherIndex) => {
      if (otherIndex === index || needed.has(otherIndex + 1)) return;
      for (const created of new Set((other.new_files ?? []).map(pathOf))) {
        if (own.has(created) || !lines.some((line) => mentions(line, created))) continue;
        notes.push(`${step.id ?? step.title}'s done_when names ${created}, a new file of ${other.id ?? other.title}, but ${step.id ?? step.title} does not need ${other.id ?? other.title}`);
      }
    });
  });
  if (plan.rollback.trim() === "") issues.push("the plan has no rollback");
  for (const scenario of scenarios) {
    if (scenario.criterion_ref && !plan.acceptance_criteria.some((c) => c.id === scenario.criterion_ref)) {
      issues.push(`scenario ${scenario.id ?? scenario.title} is tied to ${scenario.criterion_ref}, which is not a criterion of the plan`);
    }
  }
  return { ok: issues.length === 0, issues, notes };
}
