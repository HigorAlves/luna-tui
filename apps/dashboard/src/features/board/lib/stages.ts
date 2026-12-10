import type { Stage, StageGroupName, StageId, Task } from "../types"

/** The eight fixed stages (canvas: Board — the eight stages). The stages can't be edited; Start prompts and limits can. */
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
    what: "The agent works the criteria. The band turns; the frame shows when it needs you.",
    startSends: "The recipe's first prompt",
    movesOut: "The recipe's doneWhen",
    autoOut: "recipe · PR found",
    limit: 3,
  },
  {
    id: "verify",
    name: "Verify",
    group: "Make",
    what: "Tests, CI and review on the PR. A PR first found lands here.",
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
    what: "Ready to merge, review asked. You merge from Git, after a confirmation; never an agent.",
    startSends: "Your Ship prompt (never merges)",
    movesOut: "PR merged on GitHub",
    autoOut: "merged",
  },
  {
    id: "done",
    name: "Done",
    group: null,
    what: "Folded to a rail by default. Fades after the Done window.",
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
