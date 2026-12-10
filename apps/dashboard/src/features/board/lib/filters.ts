import { boardSummary, waitsOnYou } from "./stages"
import type { Board, BoardView, Priority, Task, TaskType } from "../types"

/**
 * The board's filters, as luna-notch has them (BoardFilters.swift): a view, a project, a text search and eight
 * categories, each with several values. Any value within a category; categories together. All of it lives in the
 * URL, so a reload or a link keeps it: `?view=`, `?q=` and one comma list per category.
 */
export const CATEGORIES = ["project", "stage", "type", "priority", "label", "agent", "runs", "due"] as const
export type FilterCategory = (typeof CATEGORIES)[number]
export type TaskFilters = Record<FilterCategory, string[]>

export const EMPTY_FILTERS: TaskFilters = { project: [], stage: [], type: [], priority: [], label: [], agent: [], runs: [], due: [] }

export const CATEGORY_TITLE: Record<FilterCategory, string> = {
  project: "Project",
  stage: "Stage",
  type: "Type",
  priority: "Priority",
  label: "Label",
  agent: "Agent",
  runs: "Runs",
  due: "Due",
}

export interface FilterOption {
  id: string
  title: string
  /** A project's colour. */
  color?: string
}

const TYPE_TITLE: Record<TaskType, string> = { bug: "Bug", feature: "Feature", task: "Task", chore: "Chore" }
const PRIORITY_ORDER: Priority[] = ["urgent", "high", "medium", "low", "none"]
const PRIORITY_TITLE: Record<Priority, string> = { urgent: "Urgent", high: "High", medium: "Medium", low: "Low", none: "No priority" }
const RUN_OPTIONS: FilterOption[] = [
  { id: "running", title: "Running now" },
  { id: "waiting", title: "Waiting on you" },
  { id: "has-run", title: "Has a run" },
  { id: "never", title: "Never run" },
]
const DUE_OPTIONS: FilterOption[] = [
  { id: "overdue", title: "Overdue" },
  { id: "soon", title: "Due soon" },
  { id: "none", title: "No due date" },
]
const KNOWN_AGENTS = ["Claude Code", "Codex"]

type Params = { get(key: string): string | null }

const list = (raw: string | null): string[] => (raw ? raw.split(",").filter(Boolean) : [])
const copy = (params: { toString(): string }) => new URLSearchParams(params.toString())

/** The harness that runs (or last ran) a task: its newest run's, the task's own, or the one its line names. */
export function agentOf(task: Task): string | undefined {
  const named = task.line?.split(" · ")[0]
  return task.runs[0]?.harness ?? task.harness ?? (named && KNOWN_AGENTS.includes(named) ? named : undefined)
}

const isOverdue = (t: Task) => t.stage !== "done" && Boolean(t.due && /overdue/i.test(t.due))
const isDueSoon = (t: Task) => t.stage !== "done" && !isOverdue(t) && Boolean(t.due && t.dueSoon)

/** An option's test on one task. */
function matchesOption(t: Task, category: FilterCategory, id: string): boolean {
  switch (category) {
    case "project":
      return t.projectId === id
    case "stage":
      return t.stage === id
    case "type":
      return t.type === id
    case "priority":
      return t.priority === id
    case "label":
      return t.labels.includes(id)
    case "agent":
      return agentOf(t) === id
    case "runs":
      if (id === "running") return t.state === "working"
      if (id === "waiting") return t.state === "waiting"
      if (id === "has-run") return t.runs.length > 0 || t.agent !== undefined
      return t.runs.length === 0 && t.agent === undefined
    case "due":
      if (id === "overdue") return isOverdue(t)
      if (id === "soon") return isDueSoon(t)
      return !t.due
  }
}

/** Any value within a category, all categories together. */
export function matchesFilters(t: Task, filters: TaskFilters): boolean {
  return CATEGORIES.every((c) => filters[c].length === 0 || filters[c].some((id) => matchesOption(t, c, id)))
}

const BUILT_IN: Record<string, (t: Task) => boolean> = {
  agents: (t) => t.state === "working",
  due: (t) => Boolean(t.dueSoon) || isOverdue(t),
}

export interface BoardFilterState {
  /** The picked view, when it is not Everything. */
  view?: BoardView
  /** A view the user saved (its query is in `filters`). */
  saved: boolean
  /** What the categories filter: a saved view's, with the URL's own on top. */
  filters: TaskFilters
  /** The text search (the sidebar's "Find a task"). */
  q: string
}

function readFilters(params: Params): TaskFilters {
  const out = { ...EMPTY_FILTERS }
  for (const c of CATEGORIES) out[c] = list(params.get(c))
  return out
}

function sanitize(filters: TaskFilters): TaskFilters {
  const keep = (values: string[], allowed: string[]) => values.filter((v) => allowed.includes(v))
  return {
    ...filters,
    type: keep(filters.type, Object.keys(TYPE_TITLE)),
    priority: keep(filters.priority, PRIORITY_ORDER),
    runs: keep(filters.runs, RUN_OPTIONS.map((o) => o.id)),
    due: keep(filters.due, DUE_OPTIONS.map((o) => o.id)),
  }
}

export function parseFilterState(params: Params, board: Board): BoardFilterState {
  const view = board.views.find((v) => v.id === params.get("view") && v.id !== "everything")
  const saved = Boolean(view && view.icon === "saved")
  const own = sanitize(readFilters(params))
  const stored = saved && view?.query ? sanitize(readFilters(new URLSearchParams(view.query))) : EMPTY_FILTERS
  const filters = { ...stored }
  for (const c of CATEGORIES) if (own[c].length) filters[c] = own[c]
  const storedQ = saved && view?.query ? (new URLSearchParams(view.query).get("q") ?? "") : ""
  return { view, saved, filters, q: (params.get("q") ?? storedQ).trim() }
}

function inView(t: Task, state: BoardFilterState): boolean {
  const rule = state.view ? BUILT_IN[state.view.id] : undefined
  return !rule || rule(t)
}

function matchesText(t: Task, q: string): boolean {
  const needle = q.toLowerCase()
  return !needle || t.id.toLowerCase().includes(needle) || t.title.toLowerCase().includes(needle)
}

/** The tasks the URL's view, text and filters leave. The header, the columns and the list all show this result. */
export function applyBoardFilters(board: Board, params: Params): Task[] {
  const state = parseFilterState(params, board)
  return board.tasks.filter((t) => inView(t, state) && matchesText(t, state.q) && matchesFilters(t, state.filters))
}

/** Tasks the view and the text leave, before the categories: what the menu's counts start from. */
export function inViewAndText(tasks: Task[], state: BoardFilterState): Task[] {
  return tasks.filter((t) => inView(t, state) && matchesText(t, state.q))
}

// ---- the menu --------------------------------------------------------------------------------------------------

/** The options, and any picked one no longer offered, so it can be seen and unticked. */
export function categoryOptions(board: Board, category: FilterCategory, picked: string[] = []): FilterOption[] {
  let options: FilterOption[]
  switch (category) {
    case "project":
      options = board.projects.map((p) => ({ id: p.id, title: p.name, color: p.color }))
      break
    case "stage":
      options = board.stages.map((s) => ({ id: s.id, title: s.name }))
      break
    case "type":
      options = (Object.keys(TYPE_TITLE) as TaskType[]).map((id) => ({ id, title: TYPE_TITLE[id] }))
      break
    case "priority":
      options = PRIORITY_ORDER.map((id) => ({ id, title: PRIORITY_TITLE[id] }))
      break
    case "label":
      options = [...new Set([...board.tasks.flatMap((t) => t.labels), ...picked])].sort().map((id) => ({ id, title: id }))
      break
    case "agent":
      options = [...new Set([...KNOWN_AGENTS, ...board.tasks.flatMap((t) => agentOf(t) ?? []), ...picked])].map((id) => ({ id, title: id }))
      break
    case "runs":
      return RUN_OPTIONS
    case "due":
      return DUE_OPTIONS
  }
  const missing = picked.filter((id) => !options.some((o) => o.id === id)).map((id) => ({ id, title: category === "project" ? "A deleted project" : id }))
  return [...options, ...missing]
}

/** How many tasks each option would leave "with the rest applied". Keyed "category:option". */
export function optionCounts(pool: Task[], filters: TaskFilters, board: Board): Record<string, number> {
  const out: Record<string, number> = {}
  for (const c of CATEGORIES) {
    for (const o of categoryOptions(board, c, filters[c])) {
      const set = { ...filters, [c]: [o.id] }
      out[`${c}:${o.id}`] = pool.filter((t) => matchesFilters(t, set)).length
    }
  }
  return out
}

/** The category's value: "Any", one name, "Build, Verify", or a count past two (past one on the rail). */
export function categoryValue(filters: TaskFilters, category: FilterCategory, board: Board, short = false): string {
  const picked = filters[category]
  if (picked.length === 0) return "Any"
  const names = categoryOptions(board, category, picked)
    .filter((o) => picked.includes(o.id))
    .map((o) => o.title)
  return names.length <= (short ? 1 : 2) ? names.join(", ") : String(names.length)
}

export function activeCategories(filters: TaskFilters): FilterCategory[] {
  return CATEGORIES.filter((c) => filters[c].length > 0)
}

export const toggleValue = (values: string[], value: string): string[] => (values.includes(value) ? values.filter((v) => v !== value) : [...values, value])

export interface FilterToken {
  kind: "view" | "category" | "search"
  key: string
  value: string
  category?: FilterCategory
  /** The project's colour, when one project is picked. */
  color?: string
}

/** What the filter bar shows: a token per active category; a saved view is one "View" token. */
export function filterTokens(state: BoardFilterState, board: Board): FilterToken[] {
  const tokens: FilterToken[] = []
  if (state.view) tokens.push({ kind: "view", key: "View", value: state.view.name })
  if (!state.saved) {
    for (const c of activeCategories(state.filters)) {
      const color = c === "project" && state.filters.project.length === 1 ? board.projects.find((p) => p.id === state.filters.project[0])?.color : undefined
      tokens.push({ kind: "category", key: CATEGORY_TITLE[c], value: categoryValue(state.filters, c, board), category: c, color })
    }
    if (state.q) tokens.push({ kind: "search", key: "Search", value: state.q })
  }
  return tokens
}

/** Anything narrows the board: a view, a text or a category. */
export const isFiltering = (state: BoardFilterState): boolean => Boolean(state.view) || state.q !== "" || activeCategories(state.filters).length > 0

// ---- the URL ---------------------------------------------------------------------------------------------------

function setList(params: URLSearchParams, key: string, values: string[]) {
  if (values.length) params.set(key, values.join(","))
  else params.delete(key)
}

/** A copy of the params with one category set (an empty one is removed). Changing a saved view's filter leaves the view. */
export function writeCategory(params: { toString(): string }, board: Board, category: FilterCategory, values: string[]): URLSearchParams {
  const current = copy(params)
  const state = parseFilterState(current, board)
  if (state.saved) {
    current.delete("view")
    for (const c of CATEGORIES) setList(current, c, state.filters[c])
    if (state.q) current.set("q", state.q)
  }
  setList(current, category, values)
  return current
}

/** Everything that filters, gone: the view, the text and every category. Layout, task and the rest stay. */
export function clearFilters(params: { toString(): string }): URLSearchParams {
  const next = copy(params)
  for (const key of ["view", "q", ...CATEGORIES]) next.delete(key)
  return next
}

export function removeView(params: { toString(): string }): URLSearchParams {
  const next = copy(params)
  next.delete("view")
  return next
}

export function removeSearch(params: { toString(): string }): URLSearchParams {
  const next = copy(params)
  next.delete("q")
  return next
}

/** The query a saved view stores: the categories and the text, nothing of the layout. */
export function viewQuery(state: BoardFilterState): string {
  const out = new URLSearchParams()
  for (const c of CATEGORIES) setList(out, c, state.filters[c])
  if (state.q) out.set("q", state.q)
  return out.toString()
}

// ---- the header ------------------------------------------------------------------------------------------------

/** The view's name, else the project's, else "Everything". */
export function titleFor(state: BoardFilterState, board: Board): string {
  if (state.view) return state.view.name
  const [only] = state.filters.project
  return (state.filters.project.length === 1 && board.projects.find((p) => p.id === only)?.name) || "Everything"
}

/** "13 open · 2 waiting on you · 2 agents working", or "4 of 10 open match" while anything filters. */
export function summaryFor(state: BoardFilterState, board: Board, tasks: Task[]): string {
  if (!isFiltering(state)) return boardSummary(tasks)
  const open = (ts: Task[]) => ts.filter((t) => t.stage !== "done").length
  return `${open(tasks)} of ${open(board.tasks)} open match`
}

export const waitingOnYou = (board: Board): number => board.tasks.filter((t) => t.stage !== "done" && waitsOnYou(t)).length
