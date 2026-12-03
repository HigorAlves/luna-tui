// How a plan's scenarios grow across the test designer's rounds and a re-plan. A designer answers with what it adds or changes; the machine keeps
// the rest. Nothing is lost by not being repeated: a scenario leaves only when the designer drops it by id with a reason, replaces it by id, or the
// plan no longer has its criterion. Criteria are matched by their text, since their numbers move from plan to plan. Pure.
import { type Criterion, type Scenario, criteriaOf } from "@hardness/contracts";

import type { ApprovalRow } from "@domain/tasks/task.ts";
import { approvedScenarios } from "@domain/pipeline/stage-input.ts";

const flat = (text: string | null | undefined): string => (text ?? "").toLowerCase().replace(/\s+/g, " ").trim();
/** What makes two scenarios the same one: the same given, when and then under the same criterion (a v1 case: its title). */
const keyOf = (s: Scenario): string => [s.criterion_ref ?? flat(s.criterion), flat(s.given), flat(s.when), flat(s.then), s.when || s.then ? "" : flat(s.title)].join("\u0000");

const textOf = (s: Scenario, from: readonly Criterion[]): string => flat(from.find((c) => c.id === s.criterion_ref)?.text ?? s.criterion);

/** The scenarios whose criterion (by its text) is still in `to`, tied to it there; `lost` names those whose criterion is gone or reworded. */
export function carryScenarios(scenarios: readonly Scenario[], from: readonly Criterion[], to: readonly Criterion[]): { kept: Scenario[]; lost: Scenario[] } {
  const at = new Map(to.map((c) => [flat(c.text), c]));
  const kept: Scenario[] = [];
  const lost: Scenario[] = [];
  for (const s of scenarios) {
    const criterion = at.get(textOf(s, from));
    if (criterion) kept.push({ ...s, criterion_ref: criterion.id, criterion: criterion.text });
    else lost.push(s);
  }
  return { kept, lost };
}

/** The approved plan gates of a card, newest first, each with its scenarios and its criteria. */
function approvedPlans(approvals: readonly ApprovalRow[]): { scenarios: Scenario[]; criteria: Criterion[] }[] {
  return approvals
    .filter((a) => a.kind === "awaiting_approval" && a.decision === "approved" && a.requested.outcome === undefined && Array.isArray(a.requested.cases))
    .map((a) => {
      const plan = a.requested.plan as { acceptance_criteria?: unknown } | undefined;
      const own = Array.isArray(plan?.acceptance_criteria) ? (plan.acceptance_criteria as Criterion[]) : [];
      const named = Array.isArray(a.requested.criteria) ? criteriaOf(a.requested.criteria.map((c) => (typeof c === "string" ? c : String((c as { text?: unknown }).text ?? "")))) : [];
      return { scenarios: approvedScenarios([a]), criteria: own.length > 0 ? own : named };
    })
    .reverse();
}

/**
 * The scenarios a re-plan starts from: for each criterion of the new plan, those of the newest approved plan that had any for it. A later plan that
 * left a criterion without a scenario (excused, or a list cut short) does not erase what an earlier one was approved with.
 */
export function approvedBaseline(approvals: readonly ApprovalRow[], criteria: readonly Criterion[]): Scenario[] {
  const out: Scenario[] = [];
  const ids = new Set<string>();
  const covered = new Set<string>();
  for (const plan of approvedPlans(approvals)) {
    const { kept } = carryScenarios(plan.scenarios, plan.criteria, criteria);
    const fresh = kept.filter((s) => !covered.has(s.criterion_ref!) && !(s.id && ids.has(s.id)));
    for (const s of fresh) {
      out.push(s);
      if (s.id) ids.add(s.id);
    }
    for (const s of fresh) covered.add(s.criterion_ref!);
  }
  return out;
}

/** Every scenario a plan of the card was approved with: a new scenario's number comes after all of theirs. */
export const everApproved = (approvals: readonly ApprovalRow[]): Scenario[] => approvedPlans(approvals).flatMap((p) => p.scenarios);

export interface DesignRound {
  /** What the designer answered, in order. */
  answered: readonly Scenario[];
  /** For each answered one, the id it takes the place of, when it named one. */
  replaces?: readonly (string | null)[];
  /** Scenarios it says no longer hold, with why. */
  drops?: readonly { id: string; reason: string }[];
}

/**
 * One design round folded into the scenarios so far: an answered one that names an id takes its place, one that is already there changes nothing,
 * any other is added; a dropped one leaves with its reason. Ids stay unique: an answered one whose id is taken by another scenario gets a free number.
 */
export function foldRound(prior: readonly Scenario[], round: DesignRound): { cases: Scenario[]; dropped: { id: string; reason: string }[] } {
  const known = new Set(prior.flatMap((s) => (s.id ? [s.id] : [])));
  const dropped = (round.drops ?? []).filter((d) => known.has(d.id) && d.reason.trim() !== "");
  const gone = new Set(dropped.map((d) => d.id));
  round.answered.forEach((_, i) => {
    const named = round.replaces?.[i];
    const before = named ? prior.find((s) => s.id === named) : undefined;
    // A replacement that says the same as what it replaces changes nothing: the original keeps its id and its written test.
    if (before && keyOf(before) !== keyOf(round.answered[i]!)) gone.add(named!);
  });
  const cases = prior.filter((s) => !(s.id && gone.has(s.id)));
  const keys = new Set(cases.map(keyOf));
  const used = new Set([...known, ...cases.flatMap((s) => (s.id ? [s.id] : []))]);
  let top = Math.max(0, ...[...used, ...round.answered.map((s) => s.id ?? "")].map((id) => Number(/^S(\d+)$/.exec(id)?.[1] ?? 0)));
  for (const s of round.answered) {
    if (keys.has(keyOf(s))) continue;
    keys.add(keyOf(s));
    // A v1 case has no id and takes none.
    if (!s.id) {
      cases.push(s);
      continue;
    }
    const id = used.has(s.id) ? `S${++top}` : s.id;
    used.add(id);
    cases.push({ ...s, id });
  }
  return { cases, dropped };
}

/** The criteria of a plan with no scenario that an approved plan of the card had one for: lost on the way, not untestable. */
export function lostCriteria(approvals: readonly ApprovalRow[], criteria: readonly Criterion[], gaps: readonly string[]): string[] {
  const had = new Set(approvedBaseline(approvals, criteria).map((s) => s.criterion_ref));
  return gaps.filter((id) => had.has(id));
}
