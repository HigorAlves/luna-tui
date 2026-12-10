/**
 * The board's view model, drawn from the Luna UI Study canvas (Board page). The machine's API speaks
 * `@hardness/contracts` (`COLUMNS`, where "Plan" is this board's "Approved"); a mapper in `services/` will turn
 * one into the other when the dashboard connects to it. Until then `services/mock-data.ts` fills these shapes.
 */

/** The eight fixed stages, in board order. */
export type StageId = "intake" | "triage" | "approved" | "build" | "verify" | "evidence" | "ship" | "done"

export type StageGroupName = "Plan" | "Make" | "Ship"

/** A click only you make to move a card out of a stage. */
export type Gate = "Approve" | "Start" | "Looks right"

export interface Stage {
  id: StageId
  name: string
  group: StageGroupName | null
  /** What the stage is for, one line. */
  what: string
  /** Who or what moves a card in. */
  movesIn?: string
  /** What Start sends from this stage, or why it is not started from here. */
  startSends: string
  /** Who or what moves a card out. */
  movesOut?: string
  /** Set when leaving the stage is your click only (a purple gate). */
  gateOut?: Gate
  /** What moves it otherwise (a grey arrow): a recipe, GitHub. */
  autoOut?: string
  /** Card limit; past it the header turns amber, nothing is refused. Intake and Done take none. */
  limit?: number
}

export type Priority = "urgent" | "high" | "medium" | "low" | "none"

export type TaskType = "bug" | "feature" | "task" | "chore"

/**
 * What a card says about now. One state per card:
 * - `ready`: in Approved, Start shows (when the project has a folder).
 * - `working`: an agent runs; the band turns, `progress` fills.
 * - `waiting`: an agent asks you something (Allow / Deny); the only amber frame.
 * - `approval`: Triage done, Approve shows.
 * - `checks-failing`: GitHub's attention, a red chip, not a frame.
 * - `evidence`: the packet is in, `evidence.seen` says if you opened it.
 * - `ready-to-merge`: PR green, review asked.
 * - `idle`: nothing to say.
 */
export type TaskState = "ready" | "working" | "waiting" | "approval" | "checks-failing" | "evidence" | "ready-to-merge" | "idle"

export interface Project {
  id: string
  name: string
  /** The project's colour dot. */
  color: string
  /** Folder on this machine; without one, Start and the agent row are hidden. */
  folder: string | null
  /** e.g. "10 open · 2 running · 2 waiting", or "1 open · no folder". */
  status: string
  /** Approve takes a card straight from Intake. */
  skipsTriage?: boolean
  /** Green checks move a card from Verify to Ship. */
  skipsEvidence?: boolean
}

/** The built-in views (Everything, Agents working, Due soon) and the ones you saved from a filter. */
export interface BoardView {
  id: string
  name: string
  icon: "everything" | "agents" | "due" | "saved"
  /** A saved view's query string (the filter params it restores). */
  query?: string
}

export interface Template {
  id: string
  name: string
  estimate: string
}

export interface Criterion {
  id: string
  text: string
  done: boolean
  /** Where it was proven, e.g. "passed in Verify". */
  note?: string
}

export interface Subtask {
  id: string
  text: string
  done: boolean
}

export type Actor = { kind: "you"; name: string; initials: string } | { kind: "agent"; name: string; initials: string }

export interface ActivityItem {
  id: string
  actor: Actor
  text: string
  /** Display time, e.g. "10:24". */
  at: string
  kind: "comment" | "event"
}

export interface Run {
  id: string
  label: string
  harness: string
  model: string
  status: "running" | "finished" | "failed" | "stopped"
  startedAt: string
  duration: string
  costUsd: number
}

export interface Change {
  path: string
  added: number
  removed: number
}

export interface TimelineEvent {
  at: string
  actor: Actor
  text: string
  /** The line that is happening now. */
  now?: boolean
}

/** One stage of a task's history, for the Timeline tab and the full page. */
export interface TimelineStage {
  stage: StageId
  /** "28m", or "18m of 4h" while current. */
  duration?: string
  /** When the card entered it, e.g. "Tue 09:12"; for a future stage, when it will happen. */
  when: string
  summary?: { actor: Actor; text: string }
  /** e.g. "5h 37m waiting on you". */
  waitedOnYou?: string
  events?: TimelineEvent[]
  status: "past" | "now" | "next"
}

/** Where a task's time went: agents, you, waiting for Start. Shares sum to 1. */
export interface TimeSplit {
  total: string
  since: string
  parts: { kind: "agents" | "you" | "waiting" | "other"; label: string; share: number }[]
}

export interface AgentRun {
  /** "Working", "Waiting on you"… */
  label: string
  /** e.g. "phase 3 of 5, implement". */
  phase: string
  /** e.g. "Edit HookServer.swift". */
  step: string
  elapsed: string
  spentUsd: number
  budgetUsd: number
  /** 0..1, the thin bar on the card. */
  progress: number
}

/** GitHub's attention on the card's PR, drawn as a chip, never a frame. */
export type GitHubAttention = "checks-failing" | "changes-asked" | "conflicts" | "ready-to-merge" | "review-asked"

export type ChipTone = "plain" | "good" | "warn" | "bad"

export interface Task {
  id: string
  title: string
  stage: StageId
  state: TaskState
  projectId: string
  priority: Priority
  type: TaskType
  labels: string[]
  /** e.g. "3h". */
  estimate?: string
  spent?: string
  due?: string
  /** True when due today or past: the chip reads red. */
  dueSoon?: boolean
  planned?: string
  /** The card's "one line about now". */
  line?: string
  criteria: Criterion[]
  subtasks: Subtask[]
  description?: string
  agent?: AgentRun
  /** What the agent waits on you for (state `waiting`). */
  ask?: string
  pr?: { number: number; status: string }
  checksFailing?: number
  evidence?: { shots: number; seen: boolean }
  jira?: { key: string; status: string }
  branch?: string
  runsOn?: string
  harness?: string
  activity: ActivityItem[]
  runs: Run[]
  changes: Change[]
  timeline: TimelineStage[]
  timeSplit?: TimeSplit
  clocks?: { label: string; value: string; over?: boolean }[]
  createdAt: string
  updatedAt: string
  /** ISO time it reached Done, for the Done window. */
  doneAt?: string
  /** GitHub's attention on the PR. */
  github?: GitHubAttention
  /** The engine the ticket picked, e.g. "Opus 5.5". */
  engine?: string
  /** A stage or waiting clock past 80%: "Build 3h 20m of 4h" (warn), "over by 1h 10m" (bad). */
  clock?: { text: string; tone: ChipTone }
  /** Paused for budget: "$5.10 of $5 · paused", and what Raise sets. */
  budgetPaused?: { text: string; raiseTo: string }
  /** Auto-approval counting down: "Approves itself at 10:57". */
  approvesAt?: string
  /** Luna approved it (auto-approval): "Approved by Luna · 10:42"; Undo while in Approved. */
  approvedByLuna?: string
  /** Past the waiting gate: the frame turns red, "Over · waiting on you". */
  waitingOver?: boolean
  /** Planned for a day and rolled over N times. */
  rolledOver?: number
  /** Something new in the session since you last looked. */
  unread?: boolean
  /** "Does not repeat", "Every weekday"… */
  repeat?: string
  /** The prompt Start sends and who runs it, under the title when Start shows: "Approved's prompt · Claude Code". */
  startLine?: string
}

export interface Board {
  stages: Stage[]
  /** Every open and done task, in board order. */
  tasks: Task[]
  projects: Project[]
  views: BoardView[]
  templates: Template[]
}

/** What the New task title's tokens fill (`#label @project =45m !1 tomorrow`). */
export interface QuickCapture {
  title: string
  labels: string[]
  project?: string
  estimateMinutes?: number
  priority?: Priority
  /** ISO date, YYYY-MM-DD. */
  planned?: string
}

/** A repository found on this machine for New project. */
export interface FoundRepo {
  name: string
  group?: string
  remote?: string
  branch?: string
  lastCommit: string
  alreadyProject?: boolean
}
