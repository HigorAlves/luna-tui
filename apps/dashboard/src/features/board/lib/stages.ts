import type { Project, Stage, StageGroupName, StageId, Task } from "../types"

/** The eight fixed stages, as luna-notch ships them (BoardStage.swift). The stages can't be edited; Start prompts and limits can. */
export const STAGES: Stage[] = [
  {
    id: "intake",
    name: "Intake",
    group: "Plan",
    what: "Everything lands here: capture, quick add, templates.",
    movesIn: "Anyone, anything new",
    startSends: "Nothing: not started from here",
    autoOut: "you",
  },
  {
    id: "triage",
    name: "Triage",
    group: "Plan",
    what: "Is it real, how big, done when? Criteria, estimate, labels, questions.",
    startSends: "Triage the ticket: check it, write criteria and an estimate",
    movesOut: "Only Approve",
    gateOut: "Approve",
  },
  {
    id: "approved",
    name: "Approved",
    group: "Plan",
    what: "The plan you agreed to. Waits for Start, in the order you set.",
    movesIn: "Your Approve, or the project's auto-approval if you turned it on; never an agent or harness",
    startSends: "Start moves the card to Build",
    movesOut: "Start, your click",
    gateOut: "Start",
  },
  {
    id: "build",
    name: "Build",
    group: "Make",
    what: "The agent works the criteria.",
    startSends: "The recipe's first prompt",
    movesOut: "The recipe's doneWhen",
    autoOut: "recipe · PR found",
    limit: 3,
  },
  {
    id: "verify",
    name: "Verify",
    group: "Make",
    what: "Tests, CI and review on the pull request. A pull request first found lands here.",
    startSends: "The job: failing checks, review comments, conflicts",
    movesOut: "Checks green",
    autoOut: "checks green",
  },
  {
    id: "evidence",
    name: "Evidence",
    group: "Make",
    what: "Proof it works: screenshots, a recording, each criterion ticked.",
    startSends: "Collect evidence against the criteria",
    movesOut: "You, once you've seen it",
    gateOut: "Looks right",
  },
  {
    id: "ship",
    name: "Ship",
    group: "Ship",
    what: "Ready to merge, review asked. You merge on GitHub; never an agent.",
    startSends: "Your Ship prompt (never merges)",
    movesOut: "PR merged on GitHub",
    autoOut: "merged",
  },
  {
    id: "done",
    name: "Done",
    group: "Ship",
    what: "Merged, or ticked done. Fades after the Done window.",
    movesIn: "Merged, or your tick",
    startSends: "Not started from here",
  },
]

export const STAGE_BY_ID = Object.fromEntries(STAGES.map((s) => [s.id, s])) as Record<StageId, Stage>

export const STAGE_GROUPS: { name: StageGroupName; stages: StageId[] }[] = (["Plan", "Make", "Ship"] as const).map((name) => ({
  name,
  stages: STAGES.filter((s) => s.group === name).map((s) => s.id),
}))

/** A stage's tasks, in board order. */
export function tasksInStage(tasks: Task[], stage: StageId): Task[] {
  return tasks.filter((t) => t.stage === stage)
}

/** Past the limit the header turns amber; at it, it doesn't. No limit, never. */
export function isOverLimit(count: number, limit: number | undefined): boolean {
  return limit !== undefined && count > limit
}

const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`

/** An agent's question or a plan ready for Approve: both need your click. */
export function waitsOnYou(task: Task): boolean {
  return task.state === "waiting" || task.state === "approval"
}

/** The header's summary line: "13 open · 2 waiting on you · 2 agents working". */
export function boardSummary(tasks: Task[]): string {
  const open = tasks.filter((t) => t.stage !== "done")
  const waiting = open.filter(waitsOnYou).length
  const working = open.filter((t) => t.state === "working").length
  return [`${open.length} open`, `${waiting} waiting on you`, plural(working, "agent working", "agents working")].join(" · ")
}

type ProjectRules = Pick<Project, "skipsTriage" | "skipsEvidence">

const ORDER = STAGES.map((s) => s.id)

/** Approve is offered from Triage, or from Intake when the project skips Triage (BoardLogic.canApprove). */
export function canApprove(task: Task, project: ProjectRules | undefined): boolean {
  return task.stage === "triage" || (task.stage === "intake" && Boolean(project?.skipsTriage))
}

export type Placement =
  | { ok: true; to: StageId; via?: "approve" | "looks-right"; hint: string }
  | { ok: false; hint: string }

/**
 * The one gate for your moves: drag, Move to, the stage keys, the bulk bar (BoardLogic.placement). Approved only
 * through Approve, Ship only through Looks right (or from Verify when the project skips Evidence), a card leaving
 * Done goes back to Intake, and every other stage takes any card, forward or back. `hint` is what the target
 * column's header says while the card is held over it.
 */
export function placement(task: Task, target: StageId, project: ProjectRules | undefined): Placement {
  const from = STAGE_BY_ID[task.stage].name
  if (target === task.stage) return { ok: false, hint: "" }
  if (task.stage === "done") return { ok: true, to: "intake", hint: `${from} → Intake · back` }
  if (target === "approved") {
    return canApprove(task, project)
      ? { ok: true, to: "approved", via: "approve", hint: `${from} → Approved · approves it` }
      : { ok: false, hint: `${from} → Approved · only Approve` }
  }
  if (target === "ship") {
    if (task.stage === "evidence") return { ok: true, to: "ship", via: "looks-right", hint: `${from} → Ship · looks right` }
    if (task.stage === "verify" && project?.skipsEvidence) return { ok: true, to: "ship", hint: `${from} → Ship` }
    return { ok: false, hint: `${from} → Ship · only Looks right` }
  }
  const to = STAGE_BY_ID[target].name
  if (target === "done") return { ok: true, to: "done", hint: `${from} → Done · completes it` }
  const back = ORDER.indexOf(target) < ORDER.indexOf(task.stage)
  return { ok: true, to: target, hint: `${from} → ${to}${back ? " · back" : ""}` }
}
