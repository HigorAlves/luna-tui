// What the task page reads off the rows the machine already keeps: the plan, the tests and their verdicts, the criteria, the questions and the engines.
// Pure and read-only: no pipeline decision reads any of it. Key names are the ones the plan gate's `requested` carries (`stages/plan.ts`).
import {
  COLUMN_OF,
  COMMENTS_FED_MAX,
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
  type TaskActivity,
  type TaskCardFacts,
  type EvidenceThumb,
  type TriageRecord,
  type StageEngines,
} from "@hardness/contracts";

import { FAILED_CHECK_STATES } from "@domain/verify/check-states.ts";
import { packForState } from "@domain/agents/packs.ts";
import type { ApprovalRow, StageRunRow } from "./task.ts";

const object = (value: unknown): Record<string, unknown> | null => (value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : null);
const strings = (value: unknown): string[] => (Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : []);
const text = (value: unknown): string | null => (typeof value === "string" ? value : null);

/** The part of an approval the task views read. */
type Gate = Pick<ApprovalRow, "kind" | "requested">;

/** The plan gate: the latest `awaiting_approval` approval that carries a plan (the conversation and archive outcomes carry none). */
export const planGateOf = <A extends Gate>(approvals: readonly A[]): A | null => approvals.findLast((a) => a.kind === "awaiting_approval" && a.requested.outcome === undefined && typeof a.requested.brief === "string") ?? null;

/** The approval that carries the cases: a legacy test check, else the plan gate that holds them (what the TUI reads). */
const casesGateOf = <A extends Gate>(approvals: readonly A[]): A | null =>
  approvals.findLast((a) => a.kind === "awaiting_test_check") ?? approvals.findLast((a) => a.kind === "awaiting_approval" && Array.isArray(a.requested.cases)) ?? null;

/** The plan's steps as the gate asks them (the plan document's `steps`, else the legacy `slices`). */
export const planStepsOf = (requested: Record<string, unknown>): TaskPlan["steps"] =>
  (Array.isArray(object(requested.plan)?.steps) ? (object(requested.plan)!.steps as unknown[]) : Array.isArray(requested.slices) ? requested.slices : []).flatMap((raw): TaskPlan["steps"] => {
    const step = object(raw);
    if (!step) return [];
    return [{
      description: text(step.description) ?? text(step.title) ?? "",
      files: strings(step.files ?? step.touchpoints),
      done_when: strings(step.done_when ?? step.acceptance),
      est_loc: typeof step.est_loc === "number" ? step.est_loc : 0,
    }];
  });

/** The plan gates, oldest first: the ones that carry a plan (the conversation and archive outcomes carry none). */
const planGatesOf = <A extends Gate>(approvals: readonly A[]): A[] => approvals.filter((a) => a.kind === "awaiting_approval" && a.requested.outcome === undefined && typeof a.requested.brief === "string");

/** The version of the plan a gate asked about (plan v2): its own number, else its place among the plan gates; null for a gate that is no plan gate. */
export function planVersionOf<A extends Gate>(approvals: readonly A[], gate: A): number | null {
  const at = planGatesOf(approvals).indexOf(gate);
  if (at < 0) return null;
  const version = object(gate.requested.plan)?.version;
  return typeof version === "number" ? version : at + 1;
}

/** The people's comments the plan was written with (at most what the stage reads) and the ones since: information only. */
export function commentsAround(gate: { createdAt: Date }, comments: ReadonlyArray<{ author: string; at: string }>): { seen: number; since: number } {
  const mine = comments.filter((c) => c.author === "person");
  const before = mine.filter((c) => Date.parse(c.at) <= gate.createdAt.getTime()).length;
  return { seen: Math.min(before, COMMENTS_FED_MAX), since: mine.length - before };
}

export function planViewOf(approvals: readonly ApprovalRow[], comments: ReadonlyArray<{ author: string; at: string }> = []): TaskPlan | null {
  const gate = planGateOf(approvals);
  if (!gate) return null;
  const r = gate.requested;
  const document = object(r.plan);
  const steps = planStepsOf(r);
  const risk = object(r.risk);
  const council = object(r.council);
  const scores = object(risk?.scores);
  const decided = gate.response;
  const around = commentsAround(gate, comments);
  const approvers = strings(r.approvers).length > 0 ? strings(r.approvers) : strings(decided?.approvers).length > 0 ? strings(decided?.approvers) : text(decided?.approver) ? [text(decided?.approver)!] : [];
  return {
    brief: text(r.brief) ?? "",
    assumptions: strings(r.assumptions),
    steps,
    rollback: text(r.rollback) ?? text(document?.rollback),
    risk: risk && typeof risk.level === "string" ? { level: risk.level, scores: Object.fromEntries(Object.entries(scores ?? {}).filter((entry): entry is [string, number] => typeof entry[1] === "number")) } : null,
    lane: text(r.lane),
    version: planVersionOf(approvals, gate)!,
    flags: strings(r.flagged),
    approvers,
    council: council && typeof council.passed === "boolean" ? { passed: council.passed, rounds: typeof council.rounds === "number" ? council.rounds : 0 } : null,
    state: gate.decision === null ? "waiting" : gate.decision === "approved" ? "approved" : "sent_back",
    commentsSeen: around.seen,
    commentsSince: around.since,
  };
}

/** The per-case verdicts of the newest verifying run since the newest build started: what Verify said of code that has been built again says nothing of it now. The runs are oldest first. */
const verdictsOf = (runs: ReadonlyArray<Pick<StageRunRow, "stage" | "cases">>): Map<string, boolean> => {
  const since = runs.slice(runs.findLastIndex((r) => r.stage === "implementing") + 1);
  return new Map((since.findLast((r) => r.stage === "verifying" && r.cases && r.cases.length > 0)?.cases ?? []).map((c) => [c.title, c.ok]));
};

const verifyingStage: Column = COLUMN_OF.verifying;

export function testsViewOf(approvals: readonly Gate[], runs: ReadonlyArray<Pick<StageRunRow, "stage" | "cases">>, reports: TaskReports | null | undefined): TaskTests {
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
export function criteriaStatusOf(task: Pick<Task, "criteria">, approvals: readonly Gate[], tests: TaskTests): CriterionStatus[] {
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

/** What `cardFactsOf` reads for one task: the rows its criteria, Build's slices and the Evidence Pack are made of. */
export interface CardInput {
  taskId: string;
  criteria: readonly string[];
  /** The plan and test gates, oldest first. */
  approvals: ReadonlyArray<Gate & { createdAt: Date }>;
  /** The per-case verdicts of the newest Verify run since the newest build started, if one reported any. */
  verdicts: StageRunRow["cases"];
  /** Whether a Build run exists (a feature task's). */
  built: boolean;
  /** Build's slice rows, oldest first; those before the latest plan gate belong to an earlier plan. */
  slices: ReadonlyArray<{ kind: string; slice: string | null; title: string | null; at: Date }>;
  /** The Evidence Pack's media (their count and the list as stored) and commit; null without one. */
  pack: { media: number; sha: string; files: unknown } | null;
  /** The checks the newest CI watch kept (as stored); null when none ran. */
  checks: unknown;
  /** The short shas of the packs the person gave feedback on. */
  rated: ReadonlySet<string>;
  /** The newest `stage.activity` row (a null label clears the line); null when there is none. */
  activity: { label: string | null; at: Date } | null;
  /** When the newest running stage run started; null when no stage runs. */
  running: Date | null;
  /** Whether the card is in Build now (`implementing`). */
  building: boolean;
  /** Whether the card's PR is in the Ship watch now (`awaiting_ship`). */
  shipping: boolean;
  /** The newest `stage.ship_waiting` row: what the watch waits for; null when there is none. */
  shipWait: { ready: boolean; why: string; at: Date } | null;
}

/** The facts the board's card shows, by the same rules as the detail: `criteriaStatus` counts the criteria (done = verdict `pass`), the plan's steps and the slice rows say where Build is, and `evidence.feedback` is the only record of a pack being seen. */
export function cardFactsOf(rows: CardInput): TaskCardFacts {
  const status = criteriaStatusOf({ criteria: [...rows.criteria] }, rows.approvals, testsViewOf(rows.approvals, [{ stage: "verifying", cases: rows.verdicts }], null));
  const gate = planGateOf(rows.approvals);
  const steps = gate ? planStepsOf(gate.requested) : [];
  const mine = rows.slices.filter((s) => gate !== null && s.at >= gate.createdAt);
  const committed = new Set(mine.filter((s) => s.kind === "stage.slice.committed").map((s) => s.slice));
  const on = mine.at(-1);
  const n = Math.min(committed.size, steps.length);
  return {
    criteriaDone: status.filter((c) => c.verdict === "pass").length,
    criteriaTotal: status.length,
    // Only while the card builds: after Build, a plan approved again (a re-plan for review comments) starts the count over, and "0/9" would read as work left undone.
    buildPhase: rows.building && rows.built && steps.length > 0 ? { n, of: steps.length, name: on?.title ?? on?.slice ?? steps[Math.min(n, steps.length - 1)]!.description } : null,
    activity: activityOf(rows.activity, rows.running),
    // The watch says it again at each start, so a row older than the running watch is an earlier watch's.
    shipWait: rows.shipping && rows.shipWait && rows.running && rows.shipWait.at >= rows.running ? { ready: rows.shipWait.ready, why: rows.shipWait.why, at: rows.shipWait.at.toISOString() } : null,
    runningSince: rows.running?.toISOString() ?? null,
    evidenceSummary: rows.pack ? { count: rows.pack.media, seen: rows.rated.has(rows.pack.sha.slice(0, 7)) } : null,
    evidenceThumbs: rows.pack ? thumbsOf(rows.taskId, rows.pack) : [],
    failedCheck: firstFailed(rows.checks),
  };
}

/** A line an earlier run said is not what the running stage does now. */
function activityOf(row: CardInput["activity"], running: Date | null): TaskActivity | null {
  if (!row || !row.label || !running || row.at < running) return null;
  return { label: row.label, at: row.at.toISOString() };
}

const THUMB_KINDS: readonly string[] = ["cover", "screenshot", "video"];
/** At most three thumbnails, pictures before the video, each in the pack's order; only a file the evidence route can serve (the machine's own copy has an absolute path, as `RunFiles.evidence` requires). */
function thumbsOf(taskId: string, pack: { sha: string; files: unknown }): EvidenceThumb[] {
  const thumbs = (Array.isArray(pack.files) ? pack.files : []).flatMap((raw, index): Array<{ thumb: EvidenceThumb; rank: number }> => {
    const file = object(raw);
    const path = text(file?.localPath) ?? text(file?.url);
    const kind = text(file?.kind);
    if (!file || kind === null || path === null || !path.startsWith("/") || !THUMB_KINDS.includes(kind)) return [];
    return [{ thumb: { href: `/tasks/${taskId}/evidence/${pack.sha}/${index}`, kind: kind as EvidenceThumb["kind"], label: text(file.label) ?? "" }, rank: kind === "video" ? 1 : 0 }];
  });
  return thumbs.sort((a, b) => a.rank - b.rank).slice(0, 3).map(({ thumb }) => thumb);
}

/** The first check of a CI watch that ended red, by its name. */
function firstFailed(checks: unknown): string | null {
  for (const raw of Array.isArray(checks) ? checks : []) {
    const check = object(raw);
    if (check && FAILED_CHECK_STATES.has(String(check.state).toUpperCase()) && text(check.name)) return text(check.name);
  }
  return null;
}
