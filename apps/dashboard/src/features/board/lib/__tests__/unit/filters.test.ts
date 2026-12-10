import { describe, expect, it } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Task } from "../../../types"
import { EMPTY_FILTERS, activeFilterCount, filterTasks, parseBoardParams, toggleFilterValue, writeFilters } from "../../filters"

const base = MOCK_BOARD.tasks[0] as Task
const t = (over: Partial<Task>): Task => ({ ...base, id: "X-1", state: "idle", labels: [], dueSoon: false, priority: "none", type: "task", projectId: "a", ...over })

const tasks: Task[] = [
  t({ id: "1", state: "waiting", projectId: "a", priority: "urgent", type: "bug" }),
  t({ id: "2", state: "approval", projectId: "b", priority: "high", type: "feature" }),
  t({ id: "3", state: "working", projectId: "a", labels: ["hooks"], dueSoon: true }),
  t({ id: "4", state: "idle", projectId: "c", priority: "low", type: "chore" }),
]
const ids = (ts: Task[]) => ts.map((x) => x.id)

describe("filterTasks views", () => {
  it("everything keeps all", () => expect(ids(filterTasks(tasks, "everything", EMPTY_FILTERS))).toEqual(["1", "2", "3", "4"]))
  it("waiting keeps asks and approvals", () => expect(ids(filterTasks(tasks, "waiting", EMPTY_FILTERS))).toEqual(["1", "2"]))
  it("agents keeps working", () => expect(ids(filterTasks(tasks, "agents", EMPTY_FILTERS))).toEqual(["3"]))
  it("due keeps dueSoon", () => expect(ids(filterTasks(tasks, "due", EMPTY_FILTERS))).toEqual(["3"]))
  it("hooks keeps the hooks label", () => expect(ids(filterTasks(tasks, "hooks", EMPTY_FILTERS))).toEqual(["3"]))
})

describe("filterTasks choices", () => {
  it("several values in one category match any of them", () => {
    expect(ids(filterTasks(tasks, "everything", { ...EMPTY_FILTERS, projects: ["a", "b"] }))).toEqual(["1", "2", "3"])
  })
  it("categories combine with and", () => {
    expect(ids(filterTasks(tasks, "everything", { projects: ["a"], priorities: ["urgent"], types: ["bug"] }))).toEqual(["1"])
  })
  it("combines with the view", () => {
    expect(ids(filterTasks(tasks, "waiting", { ...EMPTY_FILTERS, types: ["feature"] }))).toEqual(["2"])
  })
})

describe("url params", () => {
  it("reads view and comma lists, ignoring unknown values", () => {
    const p = new URLSearchParams("view=agents&project=a,b&priority=urgent,bogus&type=bug")
    expect(parseBoardParams(p)).toEqual({ view: "agents", filters: { projects: ["a", "b"], priorities: ["urgent"], types: ["bug"] } })
  })
  it("defaults to everything", () => expect(parseBoardParams(new URLSearchParams("view=nope")).view).toBe("everything"))
  it("writes filters and drops empty categories", () => {
    const next = writeFilters(new URLSearchParams("view=due&project=a"), { projects: [], priorities: ["high", "low"], types: [] })
    expect(next.get("project")).toBeNull()
    expect(next.get("priority")).toBe("high,low")
    expect(next.get("view")).toBe("due")
  })
  it("toggles a value and counts active choices", () => {
    expect(toggleFilterValue(["a"], "b")).toEqual(["a", "b"])
    expect(toggleFilterValue(["a", "b"], "a")).toEqual(["b"])
    expect(activeFilterCount({ projects: ["a"], priorities: ["low", "high"], types: [] })).toBe(3)
  })
})
