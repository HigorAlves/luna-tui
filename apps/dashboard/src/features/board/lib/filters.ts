import { waitsOnYou } from "./stages"
import type { Board, BoardView, Priority, Task, TaskType } from "../types"

export type ViewId = BoardView["id"]

export interface TaskFilters {
  projects: string[]
  priorities: Priority[]
  types: TaskType[]
}

export const EMPTY_FILTERS: TaskFilters = { projects: [], priorities: [], types: [] }

const VIEW_IDS: ViewId[] = ["everything", "waiting", "agents", "due", "hooks"]
const PRIORITIES: Priority[] = ["urgent", "high", "medium", "low", "none"]
const TYPES: TaskType[] = ["bug", "feature", "task", "chore"]

const VIEW_RULES: Record<string, (t: Task) => boolean> = {
  everything: () => true,
  waiting: waitsOnYou,
  agents: (t) => t.state === "working",
  due: (t) => Boolean(t.dueSoon),
  hooks: (t) => t.labels.includes("hooks"),
}

/** A view, then the Filter popover's choices: any value within a category, all categories together. */
export function filterTasks(tasks: Task[], view: ViewId, filters: TaskFilters): Task[] {
  const inView = VIEW_RULES[view] ?? VIEW_RULES.everything
  return tasks.filter(
    (t) =>
      inView(t) &&
      (filters.projects.length === 0 || filters.projects.includes(t.projectId)) &&
      (filters.priorities.length === 0 || filters.priorities.includes(t.priority)) &&
      (filters.types.length === 0 || filters.types.includes(t.type)),
  )
}

const list = (raw: string | null): string[] => (raw ? raw.split(",").filter(Boolean) : [])

/** Reads `view`, `project`, `priority` and `type` (comma lists) from the URL. Unknown values are dropped. */
export function parseBoardParams(params: { get(key: string): string | null }): { view: ViewId; filters: TaskFilters } {
  const view = params.get("view")
  return {
    view: VIEW_IDS.includes(view as ViewId) ? (view as ViewId) : "everything",
    filters: {
      projects: list(params.get("project")),
      priorities: list(params.get("priority")).filter((p): p is Priority => PRIORITIES.includes(p as Priority)),
      types: list(params.get("type")).filter((p): p is TaskType => TYPES.includes(p as TaskType)),
    },
  }
}

/** A copy of the params with the filter categories set (an empty one is removed). */
export function writeFilters(params: URLSearchParams, filters: TaskFilters): URLSearchParams {
  const next = new URLSearchParams(params.toString())
  for (const [key, values] of [
    ["project", filters.projects],
    ["priority", filters.priorities],
    ["type", filters.types],
  ] as const) {
    if (values.length) next.set(key, values.join(","))
    else next.delete(key)
  }
  return next
}

export function toggleFilterValue<T extends string>(values: T[], value: T): T[] {
  return values.includes(value) ? values.filter((v) => v !== value) : [...values, value]
}

export function activeFilterCount(filters: TaskFilters): number {
  return filters.projects.length + filters.priorities.length + filters.types.length
}

/**
 * The board screen's one entry point: the tasks the URL's view and filters leave. The header, the columns and the
 * list all receive this result; none of them filters on its own.
 */
export function applyBoardFilters(board: Board, params: { get(key: string): string | null }): Task[] {
  const { view, filters } = parseBoardParams(params)
  return filterTasks(board.tasks, view, filters)
}
