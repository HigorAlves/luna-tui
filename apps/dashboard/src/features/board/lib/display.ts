import type { Priority, Project, StageId, Task, TaskType } from "../types"
import { STAGES } from "./stages"

/** Display (BoardDisplayMenu.swift): layout, grouping, order, the Done window and what cards show. Lives in the URL. */
export type Layout = "board" | "list"
export type GroupBy = "stage" | "project" | "type" | "agent" | "priority" | "label"
export type Order = "priority-then-yours" | "manual" | "updated" | "priority" | "created"
export type DoneShown = "week" | "all" | "none"
export type CardProperty = "id" | "project" | "labels" | "estimate" | "pr" | "type" | "agent" | "branch" | "effort" | "updated" | "priority"

export interface DisplaySettings {
  layout: Layout
  groupBy: GroupBy
  order: Order
  doneShown: DoneShown
  runsOnCards: boolean
  cost: boolean
  onCards: CardProperty[]
}

export const GROUP_BY_LABEL: Record<GroupBy, string> = {
  stage: "Stage",
  project: "Project",
  type: "Type",
  agent: "Agent",
  priority: "Priority",
  label: "Label",
}

export const ORDER_LABEL: Record<Order, string> = {
  "priority-then-yours": "Priority, then yours",
  manual: "Manual",
  updated: "Updated",
  priority: "Priority",
  created: "Created",
}

export const DONE_SHOWN_LABEL: Record<DoneShown, string> = { week: "This week", all: "All", none: "None" }

/** The "On cards" chips, in the menu's order (priority is always shown, so it isn't one). */
export const CARD_PROPERTIES: { id: Exclude<CardProperty, "priority">; label: string }[] = [
  { id: "id", label: "ID" },
  { id: "project", label: "Project" },
  { id: "labels", label: "Labels" },
  { id: "estimate", label: "Estimate" },
  { id: "pr", label: "PR" },
  { id: "type", label: "Type" },
  { id: "agent", label: "Agent" },
  { id: "branch", label: "Branch" },
  { id: "effort", label: "Effort" },
  { id: "updated", label: "Updated" },
]

export const DEFAULT_DISPLAY: DisplaySettings = {
  layout: "board",
  groupBy: "stage",
  order: "priority-then-yours",
  doneShown: "week",
  runsOnCards: true,
  cost: false,
  onCards: ["id", "type", "priority", "agent", "pr", "labels", "estimate", "project"],
}

const pick = <T extends string>(value: string | null, allowed: readonly T[], fallback: T): T =>
  value !== null && (allowed as readonly string[]).includes(value) ? (value as T) : fallback

const ALL_PROPERTIES: CardProperty[] = ["id", "project", "labels", "estimate", "pr", "type", "agent", "branch", "effort", "updated", "priority"]

export function parseDisplay(params: URLSearchParams): DisplaySettings {
  const cards = params.get("cards")
  return {
    layout: pick(params.get("layout"), ["board", "list"], DEFAULT_DISPLAY.layout),
    groupBy: pick(params.get("group"), Object.keys(GROUP_BY_LABEL) as GroupBy[], DEFAULT_DISPLAY.groupBy),
    order: pick(params.get("order"), Object.keys(ORDER_LABEL) as Order[], DEFAULT_DISPLAY.order),
    doneShown: pick(params.get("done"), ["week", "all", "none"], DEFAULT_DISPLAY.doneShown),
    runsOnCards: params.get("runs") !== "0",
    cost: params.get("cost") === "1",
    onCards:
      cards === null
        ? DEFAULT_DISPLAY.onCards
        : (cards.split(",").filter((c) => (ALL_PROPERTIES as string[]).includes(c)) as CardProperty[]),
  }
}

/** Writes the settings into a copy of `params`, leaving out every value that is the default. */
export function writeDisplay(params: URLSearchParams, d: DisplaySettings): URLSearchParams {
  const next = new URLSearchParams(params.toString())
  const set = (key: string, value: string | null) => (value === null ? next.delete(key) : next.set(key, value))
  set("layout", d.layout === DEFAULT_DISPLAY.layout ? null : d.layout)
  set("group", d.groupBy === DEFAULT_DISPLAY.groupBy ? null : d.groupBy)
  set("order", d.order === DEFAULT_DISPLAY.order ? null : d.order)
  set("done", d.doneShown === DEFAULT_DISPLAY.doneShown ? null : d.doneShown)
  set("runs", d.runsOnCards ? null : "0")
  set("cost", d.cost ? "1" : null)
  const sameCards =
    d.onCards.length === DEFAULT_DISPLAY.onCards.length && d.onCards.every((c) => DEFAULT_DISPLAY.onCards.includes(c))
  set("cards", sameCards ? null : d.onCards.join(","))
  return next
}

const PRIORITY_RANK: Record<Priority, number> = { urgent: 0, high: 1, medium: 2, low: 3, none: 4 }

/** Orders a list; the board's own order is "yours" (manual). Stable, so ties keep your order. */
export function orderTasks(tasks: Task[], order: Order): Task[] {
  const indexed = tasks.map((t, i) => ({ t, i }))
  const byPriority = (a: { t: Task; i: number }, b: { t: Task; i: number }) =>
    PRIORITY_RANK[a.t.priority] - PRIORITY_RANK[b.t.priority] || a.i - b.i
  switch (order) {
    case "priority-then-yours":
    case "priority":
      return indexed.sort(byPriority).map((x) => x.t)
    case "updated":
      return indexed.sort((a, b) => b.t.updatedAt.localeCompare(a.t.updatedAt) || a.i - b.i).map((x) => x.t)
    case "created":
      return indexed.sort((a, b) => b.t.createdAt.localeCompare(a.t.createdAt) || a.i - b.i).map((x) => x.t)
    default:
      return tasks
  }
}

const WEEK_MS = 7 * 24 * 60 * 60 * 1000

/** Done shows only cards inside the Done window; an open card is always shown. */
export function inDoneWindow(task: Task, shown: DoneShown, now: Date = new Date()): boolean {
  if (task.stage !== "done") return true
  if (shown === "all") return true
  if (shown === "none") return false
  return task.doneAt ? now.getTime() - new Date(task.doneAt).getTime() <= WEEK_MS : true
}

export interface BoardColumnGroup {
  id: string
  title: string
  /** Set when the column is a stage (Group by Stage). */
  stage?: StageId
  tasks: Task[]
}

export interface GroupedBoard {
  /** Group by other than Stage: no group headers, no drops, no quick add. */
  readOnly: boolean
  columns: BoardColumnGroup[]
}

const TYPE_LABEL: Record<TaskType, string> = { bug: "Bug", feature: "Feature", task: "Task", chore: "Chore" }
const PRIORITY_LABEL: Record<Priority, string> = { urgent: "Urgent", high: "High", medium: "Medium", low: "Low", none: "No priority" }

/** The columns for a grouping (BoardView.swift: stage columns are writable, every other grouping is read-only). */
export function groupTasks(tasks: Task[], groupBy: GroupBy, projects: Project[]): GroupedBoard {
  const of = (keep: (t: Task) => boolean) => tasks.filter(keep)
  switch (groupBy) {
    case "stage":
      return {
        readOnly: false,
        columns: STAGES.map((s) => ({ id: s.id, title: s.name, stage: s.id, tasks: of((t) => t.stage === s.id) })),
      }
    case "project":
      return {
        readOnly: true,
        columns: [
          ...projects.map((p) => ({ id: p.id, title: p.name, tasks: of((t) => t.projectId === p.id) })),
          { id: "none", title: "No project", tasks: of((t) => !projects.some((p) => p.id === t.projectId)) },
        ],
      }
    case "type": {
      const used = (Object.keys(TYPE_LABEL) as TaskType[]).filter((k) => tasks.some((t) => t.type === k))
      return { readOnly: true, columns: used.map((k) => ({ id: k, title: TYPE_LABEL[k], tasks: of((t) => t.type === k) })) }
    }
    case "agent": {
      const agents = [...new Set(tasks.flatMap((t) => (t.runs.length ? [t.runs[0].harness] : [])))]
      return {
        readOnly: true,
        columns: agents.map((a) => ({ id: a, title: a, tasks: of((t) => t.runs[0]?.harness === a) })),
      }
    }
    case "priority":
      return {
        readOnly: true,
        columns: (Object.keys(PRIORITY_LABEL) as Priority[]).map((p) => ({ id: p, title: PRIORITY_LABEL[p], tasks: of((t) => t.priority === p) })),
      }
    case "label": {
      const labels = [...new Set(tasks.flatMap((t) => t.labels))].sort()
      return {
        readOnly: true,
        columns: [
          ...labels.map((l) => ({ id: l, title: l, tasks: of((t) => t.labels.includes(l)) })),
          { id: "none", title: "No label", tasks: of((t) => t.labels.length === 0) },
        ],
      }
    }
  }
}
