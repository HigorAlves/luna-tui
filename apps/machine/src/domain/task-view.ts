// What the task page reads off the rows the machine already keeps: the plan, the tests and their verdicts, the criteria, the questions and the engines.
// Pure and read-only: no pipeline decision reads any of it. Key names are the ones the plan gate's `requested` carries (`stages/plan.ts`).
import {
  COLUMN_OF,
  type Column,
  type EngineId,
  PACKS,
  ScenarioLayer,
  ScenarioType,
  type PackId,
  type Task,
  type TaskEngine,
  type TaskPlan,
  type TaskQuestion,
  type TaskTestCase,
  type TaskTests,
  type CriterionStatus,
  type TaskReports,
  type TriageRecord,
  type StageEngines,
} from "@hardness/contracts";

import { packForState } from "./packs.ts";
import type { ApprovalRow, StageRunRow } from "./task.ts";

const object = (value: unknown): Record<string, unknown> | null => (value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : null);
const strings = (value: unknown): string[] => (Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : []);
const text = (value: unknown): string | null => (typeof value === "string" ? value : null);

/** The plan gate: the latest `awaiting_approval` approval that carries a plan (the conversation and archive outcomes carry none). */
export const planGateOf = (approvals: readonly ApprovalRow[]): ApprovalRow | null => approvals.findLast((a) => a.kind === "awaiting_approval" && a.requested.outcome === undefined && typeof a.requested.brief === "string") ?? null;

/** The approval that carries the cases: a legacy test check, else the plan gate that holds them (what the TUI reads). */
const casesGateOf = (approvals: readonly ApprovalRow[]): ApprovalRow | null =>
  approvals.findLast((a) => a.kind === "awaiting_test_check") ?? approvals.findLast((a) => a.kind === "awaiting_approval" && Array.isArray(a.requested.cases)) ?? null;

export function planViewOf(approvals: readonly ApprovalRow[]): TaskPlan | null {
  const gate = planGateOf(approvals);
  if (!gate) return null;
  const r = gate.requested;
  const document = object(r.plan);
  const steps = (Array.isArray(document?.steps) ? document.steps : Array.isArray(r.slices) ? r.slices : []).flatMap((raw): TaskPlan["steps"] => {
    const step = object(raw);
    if (!step) return [];
    return [{
      description: text(step.description) ?? text(step.title) ?? "",
      files: strings(step.files ?? step.touchpoints),
      done_when: strings(step.done_when ?? step.acceptance),
      est_loc: typeof step.est_loc === "number" ? step.est_loc : 0,
    }];
  });
  const risk = object(r.risk);
  const council = object(r.council);
  const scores = object(risk?.scores);
  const decided = gate.response;
  const approvers = strings(r.approvers).length > 0 ? strings(r.approvers) : strings(decided?.approvers).length > 0 ? strings(decided?.approvers) : text(decided?.approver) ? [text(decided?.approver)!] : [];
  const planGates = approvals.filter((a) => a.kind === "awaiting_approval" && a.requested.outcome === undefined && typeof a.requested.brief === "string");
  return {
    brief: text(r.brief) ?? "",
    assumptions: strings(r.assumptions),
    steps,
    rollback: text(r.rollback) ?? text(document?.rollback),
    risk: risk && typeof risk.level === "string" ? { level: risk.level, scores: Object.fromEntries(Object.entries(scores ?? {}).filter((entry): entry is [string, number] => typeof entry[1] === "number")) } : null,
    lane: text(r.lane),
    version: typeof document?.version === "number" ? document.version : planGates.length,
    flags: strings(r.flagged),
    approvers,
    council: council && typeof council.passed === "boolean" ? { passed: council.passed, rounds: typeof council.rounds === "number" ? council.rounds : 0 } : null,
    state: gate.decision === null ? "waiting" : gate.decision === "approved" ? "approved" : "sent_back",
  };
}

/** The newest verifying run that reported per-case verdicts. */
const verdictsOf = (runs: readonly StageRunRow[]): Map<string, boolean> => new Map((runs.findLast((r) => r.stage === "verifying" && r.cases && r.cases.length > 0)?.cases ?? []).map((c) => [c.title, c.ok]));

const verifyingStage: Column = COLUMN_OF.verifying;

export function testsViewOf(approvals: readonly ApprovalRow[], runs: readonly StageRunRow[], reports: TaskReports | null | undefined): TaskTests {
  const verdicts = verdictsOf(runs);
  const rows = reports?.verify?.e2e.rows ?? [];
  const cases = (Array.isArray(casesGateOf(approvals)?.requested.cases) ? (casesGateOf(approvals)!.requested.cases as unknown[]) : []).flatMap((raw, index): TaskTestCase[] => {
    const scenario = object(raw);
    const title = text(scenario?.title);
    if (!scenario || title === null) return [];
    const ok = verdicts.get(title);
    return [{
      id: text(scenario.id) ?? `S${index + 1}`,
      title,
      criterion: text(scenario.criterion),
      type: ScenarioType.safeParse(scenario.type).data ?? "happy",
      layer: ScenarioLayer.safeParse(scenario.layer).data ?? null,
      verdict: ok === undefined ? "pending" : ok ? "pass" : "fail",
      ranIn: ok === undefined ? null : verifyingStage,
      artifacts: rows.filter((row) => row.title === title).flatMap((row) => row.artifacts),
    }];
  });
  const count = (verdict: TaskTestCase["verdict"]) => cases.filter((c) => c.verdict === verdict).length;
  const delta = reports?.verify?.coverageDelta ?? null;
  const mutation = reports?.verify?.mutation ?? null;
  return {
    cases,
    totals: { passed: count("pass"), failed: count("fail"), pending: count("pending") },
    coverage: delta ? { added: delta.total.added, covered: delta.total.covered, files: delta.files.map((f) => ({ path: f.path, added: f.added, covered: f.covered })) } : null,
    mutation: mutation ? { score: mutation.score, min: mutation.min } : null,
  };
}

/** One row per acceptance criterion: the plan's first, then the ticket's own that the plan dropped (what the TUI's `criteria_summary` does). */
export function criteriaStatusOf(task: Pick<Task, "criteria">, approvals: readonly ApprovalRow[], tests: TaskTests): CriterionStatus[] {
  const planned = planGateOf(approvals) ? strings(planGateOf(approvals)!.requested.criteria) : null;
  const names = [...(planned ?? []), ...task.criteria.filter((own) => !planned?.includes(own))];
  return names.map((criterion) => {
    const mine = tests.cases.filter((c) => c.criterion === criterion);
    const verdict: CriterionStatus["verdict"] = mine.some((c) => c.verdict === "fail") ? "fail" : mine.length > 0 && mine.every((c) => c.verdict === "pass") ? "pass" : "pending";
    return { text: criterion, planned: planned?.includes(criterion) ?? false, cases: mine.length, verdict, passedIn: verdict === "pass" ? verifyingStage : null };
  });
}

/** The questions asked of the person (the `awaiting_answers` gates, with the answers sent back) and those the triage record kept, the council's among them. */
export function questionsViewOf(approvals: readonly ApprovalRow[], record: Pick<TriageRecord, "qa" | "at"> | null): TaskQuestion[] {
  const out: TaskQuestion[] = [];
  for (const gate of approvals.filter((a) => a.kind === "awaiting_answers")) {
    const answers = object(gate.response?.answers) ?? {};
    for (const [index, raw] of (Array.isArray(gate.requested.questions) ? gate.requested.questions : []).entries()) {
      const item = object(raw);
      const question = text(item?.question);
      if (!item || question === null) continue;
      const answer = text(answers[question]);
      const options = strings(item.options);
      out.push({
        id: `${gate.id}#${index + 1}`,
        text: question,
        ...(options.length > 0 ? { options } : {}),
        answer,
        answeredBy: answer === null ? null : gate.response?.by === "machine" ? "machine" : "you",
        at: gate.createdAt.toISOString(),
        open: gate.decision === null,
      });
    }
  }
  for (const [index, qa] of (record?.qa ?? []).entries()) {
    const known = out.find((q) => q.text === qa.question);
    if (known) {
      if (known.answer === null && qa.answer !== null) Object.assign(known, { answer: qa.answer, answeredBy: qa.by === "council" ? "council" : "you" });
      continue;
    }
    out.push({ id: `record#${index + 1}`, text: qa.question, answer: qa.answer, answeredBy: qa.answer === null ? null : qa.by === "council" ? "council" : "you", at: record?.at ?? "", open: false });
  }
  return out;
}

/** One row per pack that ran in the task or that the task names an engine for: what it was set to, what it ran on, and what the runs added up to. */
export function enginesViewOf(runs: readonly StageRunRow[], stages: StageEngines, defaults: StageEngines): TaskEngine[] {
  const packOf = (run: StageRunRow): PackId | null => packForState(run.stage);
  const packs = [...new Set([...runs.flatMap((run) => packOf(run) ?? []), ...(Object.keys(stages) as PackId[])])];
  return packs.flatMap((pack): TaskEngine[] => {
    const mine = runs.filter((run) => packOf(run) === pack);
    const last = mine.at(-1);
    const state = last?.stage ?? (Object.entries(COLUMN_OF) as Array<[keyof typeof COLUMN_OF, Column]>).find(([s]) => packForState(s) === pack)?.[0];
    if (!state) return [];
    return [{
      pack,
      stage: COLUMN_OF[state],
      chosen: stages[pack] ?? null,
      default: (defaults[pack] ?? PACKS[pack].engines.default) as EngineId,
      ranOn: last?.engine ?? null,
      modelId: last?.modelId ?? null,
      effort: last?.effort ?? null,
      runs: mine.length,
      costUsd: mine.reduce((sum, run) => sum + (run.costUsd === null ? 0 : Number(run.costUsd)), 0),
      turns: mine.reduce((sum, run) => sum + (run.turns ?? 0), 0),
    }];
  });
}
