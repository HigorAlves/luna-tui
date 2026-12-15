// A narrow test change: Build named locked tests that cannot pass as they stand. When the request names tests or scenarios that resolve against
// the approved plan, the test designer is asked about those scenarios only (`onlyTestsOf`), and its answer is merged into the approved scenarios
// (`mergeTestChange`): the named scenarios are replaced in place, every other scenario, every slice and every id stays as it was. Anything that
// would touch more is refused, and the card gets the full re-plan it would have had. Pure.
import { type OnlyTests, type Scenario, scenarioText } from "@hardness/contracts";

import { safe } from "@domain/shared/sanitize/safe.ts";

const REASON_CAP = 1000;
const TITLE_MAX = 120;

export const LOCKED_STATEMENT = "Everything else is locked and stays as it is: every other scenario, every step of the plan, every id. Answer only for the scenarios listed here, and say in `replaces` which one each answer takes the place of.";

/** A locked test's file and the scenario its tag names, as the tests commit recorded them. */
export interface LockedTest {
  scenario: string;
  file: string;
}

/** The refusal's reason when no scenario of the approved plan resolves. Fixed text: the machine logs it and the plan gate shows it. */
export const NO_SCENARIO_RESOLVES = "the request names no scenario of the approved plan";

/** What the request names, resolved against the approved plan. A scenario id the plan does not have is ignored (the implementer may have invented it); a test path that is not a
 *  locked file stays in `tests` and adds no scenario; a locked file adds the scenarios it holds. Refused (with why) only when no approved scenario resolves at all, and the full
 *  re-plan then runs. `paths` are the test paths the request names, as `testPathsIn` reads them. */
export function onlyTestsOf(input: { request: string; paths: readonly string[]; locked: readonly LockedTest[]; approved: readonly Scenario[] }): { ok: true; only: OnlyTests } | { ok: false; why: string } {
  const known = new Map(input.approved.flatMap((s) => (s.id ? [[s.id, s] as const] : [])));
  const ids = [...new Set(input.request.match(/(?<![A-Za-z0-9_])S\d+(?![A-Za-z0-9_])/g) ?? [])].filter((id) => known.has(id));
  const named = new Set<string>(ids);
  const tests = new Set<string>(input.paths);
  for (const path of input.paths) for (const t of input.locked) if (t.file === path && known.has(t.scenario)) named.add(t.scenario);
  for (const id of ids) for (const t of input.locked) if (t.scenario === id) tests.add(t.file);
  if (named.size === 0) return { ok: false, why: NO_SCENARIO_RESOLVES };
  const scenarios = input.approved.filter((s) => s.id && named.has(s.id)).map((s) => ({ id: s.id!, criterion_ref: s.criterion_ref ?? null, type: s.type ?? null, given: s.given ?? null, when: s.when ?? null, then: s.then ?? null, layer: s.layer ?? null }));
  return { ok: true, only: { tests: [...tests], scenarios, reason: safe(input.request).slice(0, REASON_CAP), locked: LOCKED_STATEMENT } };
}

/** A scenario the designer wrote for a narrow change, and the locked scenario it takes the place of. */
export interface Replacement {
  replaces: string | null;
  scenario: Scenario;
}

/** What a person sees at the plan gate for the change: the scenarios before and after, the tests named and the reason. */
export interface TestChange {
  reason: string;
  tests: string[];
  scenarios: { id: string; before: string; after: string[] }[];
  /** How many scenarios the change did not touch. */
  unchanged: number;
}

export type Merged = { ok: true; cases: Scenario[]; change: TestChange } | { ok: false; why: string };

const text = (s: Scenario): string => scenarioText({ approach: s.approach, given: s.given, when: s.when, then: s.then });
const same = (a: Scenario, b: Scenario): boolean => text(a) === text(b) && (a.type ?? null) === (b.type ?? null) && (a.layer ?? null) === (b.layer ?? null);

/** The designer's answer folded into the approved scenarios. A named scenario takes its replacement in place and keeps its id; a second replacement for the same
 *  one takes the next free number just after it. A replacement identical to what it replaces leaves the original untouched. Refused (with why): an empty answer, an
 *  answer for a scenario that was not named or says none, a replacement tied to another criterion, an answer that changes nothing. */
export function mergeTestChange(input: { approved: readonly Scenario[]; only: OnlyTests; replacements: readonly Replacement[] }): Merged {
  const named = new Set(input.only.scenarios.map((s) => s.id));
  const byId = new Map(input.approved.flatMap((s) => (s.id ? [[s.id, s] as const] : [])));
  if (input.replacements.length === 0) return { ok: false, why: "the designer answered with no scenario" };
  const groups = new Map<string, Scenario[]>();
  for (const { replaces, scenario } of input.replacements) {
    if (!replaces) return { ok: false, why: "an answered scenario does not say which scenario it replaces" };
    if (!named.has(replaces)) return { ok: false, why: `the designer answered for ${replaces}, which the request did not name` };
    const original = byId.get(replaces);
    if (!original) return { ok: false, why: `${replaces} is not in the approved plan` };
    if ((scenario.criterion_ref ?? null) !== (original.criterion_ref ?? null)) return { ok: false, why: `the answer for ${replaces} proves another criterion than the one it replaces` };
    groups.set(replaces, [...(groups.get(replaces) ?? []), scenario]);
  }
  let top = Math.max(0, ...input.approved.map((s) => Number(/^S(\d+)$/.exec(s.id ?? "")?.[1] ?? 0)));
  const taken = new Set(input.approved.map((s) => s.title));
  const unique = (title: string, id: string): string => {
    const base = title.slice(0, TITLE_MAX) || id;
    return taken.has(base) ? `${base.slice(0, TITLE_MAX - id.length - 3)} (${id})` : base;
  };
  const cases: Scenario[] = [];
  const shown: TestChange["scenarios"] = [];
  for (const original of input.approved) {
    const answered = original.id ? groups.get(original.id) : undefined;
    if (!answered || (answered.length === 1 && same(answered[0]!, original))) {
      cases.push(original);
      continue;
    }
    const made = answered.map((replacement, at): Scenario => {
      const id = at === 0 ? original.id! : `S${++top}`;
      const title = unique(replacement.title, id);
      taken.add(title);
      return { ...replacement, id, title };
    });
    cases.push(...made);
    shown.push({ id: original.id!, before: text(original), after: made.map(text) });
  }
  if (shown.length === 0) return { ok: false, why: "the designer's answer changes no scenario" };
  // Belt and braces: whatever the code above did, the scenarios outside the named ones are the approved ones, in the approved order, and no id is used twice.
  const outside = input.approved.filter((s) => !named.has(s.id ?? ""));
  const found = cases.filter((c) => outside.includes(c));
  if (found.length !== outside.length || found.some((c, at) => c !== outside[at]) || new Set(cases.map((c) => c.id)).size !== cases.length) return { ok: false, why: "the merge would touch a scenario that was not named" };
  return { ok: true, cases, change: { reason: input.only.reason, tests: input.only.tests, scenarios: shown, unchanged: input.approved.length - shown.length } };
}
