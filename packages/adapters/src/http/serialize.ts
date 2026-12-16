// Database rows to the API shapes in @hardness/contracts.
import {
  type Approval,
  type Artifact,
  columnOf,
  isTerminal,
  NO_PLAN,
  NO_REFS,
  RUNNING,
  RUN_OR_GATE,
  type StageRun,
  type PlanFields,
  type Task,
  type TaskEvent,
  type TaskCardFacts,
  type TaskRefs,
  type TaskSla,
  waitsOnPerson,
} from "@hardness/contracts";

import { basename } from "node:path";

import { actionsOf, movesOf } from "@hardness/domain/tasks";
import { boardFactsOf } from "@hardness/domain/tasks";
import { cardOf } from "@hardness/domain/shared";
import { namesOf } from "@hardness/domain/tasks";
import { jiraOf } from "@hardness/domain/jira";
import type { ApprovalRow, ArtifactRow, EventRow, StageRunRow, TaskRow } from "@hardness/domain/tasks";

/** `LUNA-14`: the project's prefix and the task's number; null when either is missing. */
const identifierOf = (prefix: string | null, number: number | null): string | null => (prefix !== null && number !== null ? `${prefix}-${number}` : null);

const iso = (date: Date | null) => (date ? date.toISOString() : null);

/** The clocks are computed by the caller (packages/application/src/inbox/sla.ts) when it has the task's history; a plain call shows none. */
export const toTask = (
  row: TaskRow,
  usage: { spentUsd: number; workedMs: number } | null = null,
  sla: TaskSla | null = null,
  glance: (Pick<Task, "lastRun" | "gate"> & Partial<Pick<Task, "hold">> & { plan?: PlanFields; refs?: TaskRefs; card?: TaskCardFacts }) | null = null,
  budget: Task["budget"] | null = null,
): Task => {
  const facts = boardFactsOf(row, glance?.gate ?? null, glance?.hold ?? null);
  return {
  id: row.id,
  title: row.title,
  description: row.description,
  criteria: row.criteria,
  repoPath: row.repoPath,
  source: row.source,
  route: row.route,
  branch: row.branch,
  worktreePath: row.worktreePath,
  state: row.state,
  column: columnOf(row.state, row.resumeTo, row.session),
  // A state that holds a stage or a gate waits on a person only while an approval is open.
  waitingOnYou: waitsOnPerson(row.state, (glance?.gate ?? null) !== null),
  running: (RUNNING.has(row.state) || (RUN_OR_GATE.has(row.state) && (glance?.gate ?? null) === null)) && !row.queued,
  queued: row.queued,
  retries: row.retries,
  resumeTo: row.resumeTo,
  reason: row.reason,
  archiveReason: row.archiveReason ?? null,
  spentUsd: usage?.spentUsd ?? null,
  ...(budget ? { budget } : {}),
  workedMs: usage?.workedMs ?? null,
  diff: row.diffAdded !== null && row.diffRemoved !== null ? { added: row.diffAdded, removed: row.diffRemoved } : null,
  tests: row.testsPassed !== null && row.testsTotal !== null ? { passed: row.testsPassed, total: row.testsTotal } : null,
  jira: jiraOf(row),
  sla,
  stages: row.stages ?? {},
  classification: row.classification ?? null,
  record: row.record ?? null,
  evidence: row.evidence ?? null,
  ...cardOf(row),
  seq: Number(row.seq),
  lastRun: glance?.lastRun ?? null,
  gate: glance?.gate ?? null,
  ...NO_PLAN,
  ...(glance?.plan ?? {}),
  number: row.number ?? null,
  identifier: identifierOf(glance?.refs?.projectRef?.prefix ?? null, row.number ?? null),
  ...NO_REFS,
  ...(glance?.refs ?? {}),
  criteriaDone: glance?.card?.criteriaDone ?? 0,
  criteriaTotal: glance?.card?.criteriaTotal ?? row.criteria.length,
  buildPhase: glance?.card?.buildPhase ?? null,
  activity: glance?.card?.activity ?? null,
  shipWait: glance?.card?.shipWait ?? null,
  runningSince: glance?.card?.runningSince ?? null,
  evidenceSummary: glance?.card?.evidenceSummary ?? null,
  evidenceThumbs: glance?.card?.evidenceThumbs ?? [],
  failedCheck: glance?.card?.failedCheck ?? null,
  repo: row.repo ?? null,
  execution: row.execution ?? "pipeline",
  session: row.session ?? null,
  editedBySession: Object.keys(row.editedBySession ?? {}).sort(),
  hold: glance?.hold ?? null,
  completedAt: isTerminal(row.state) ? iso(row.stateSince ?? row.updatedAt) : null,
  actions: actionsOf(facts),
  moves: movesOf(facts).map(({ command: _command, ...move }) => move),
  createdAt: row.createdAt.toISOString(),
  updatedAt: row.updatedAt.toISOString(),
  };
};

export const toStageRun = (row: StageRunRow): StageRun => ({
  id: row.id,
  stage: row.stage,
  attempt: row.attempt,
  status: row.status,
  outcome: row.outcome,
  // numeric comes back from pg as a string.
  costUsd: row.costUsd === null ? null : Number(row.costUsd),
  turns: row.turns,
  cases: row.cases,
  engine: row.engine ?? null,
  runtime: row.runtime ?? null,
  modelId: row.modelId ?? null,
  sdkVersion: row.sdkVersion ?? null,
  fingerprint: row.fingerprint ?? null,
  effort: row.effort ?? null,
  tokens: row.tokens ?? null,
  error: row.error ?? null,
  durationMs: row.endedAt ? row.endedAt.getTime() - row.startedAt.getTime() : null,
  startedAt: row.startedAt.toISOString(),
  endedAt: iso(row.endedAt),
});

export const toApproval = (row: ApprovalRow): Approval => ({
  id: row.id,
  kind: row.kind,
  requested: row.requested,
  decision: row.decision,
  reason: row.reason,
  response: row.response,
  createdAt: row.createdAt.toISOString(),
  decidedAt: iso(row.decidedAt),
});

/** A logged row as a stream event, with the diagram's name(s) for the fact it records when it has one. */
export const toEvent = (row: EventRow): TaskEvent => {
  const names = namesOf(row);
  return {
    id: String(row.id),
    taskId: row.taskId,
    kind: row.kind,
    payload: row.payload,
    at: row.at.toISOString(),
    ...(names.length > 0 ? { names } : {}),
  };
};

export const toArtifact = (row: ArtifactRow): Artifact => ({
  id: row.id,
  stageRunId: row.stageRunId,
  kind: row.kind,
  path: row.path,
  name: basename(row.path),
  href: `/tasks/${row.taskId}/artifacts/${row.id}`,
  label: row.label,
  sha256: row.sha256,
  createdAt: row.createdAt.toISOString(),
});
