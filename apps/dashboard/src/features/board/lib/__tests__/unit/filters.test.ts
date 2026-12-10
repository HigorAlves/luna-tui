import { describe, expect, it } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Board, Task } from "../../../types"
import {
  CATEGORIES,
  activeCategories,
  applyBoardFilters,
  categoryOptions,
  categoryValue,
  clearFilters,
  filterTokens,
  optionCounts,
  parseFilterState,
  summaryFor,
  titleFor,
  viewQuery,
  writeCategory,
} from "../../filters"

const base = MOCK_BOARD.tasks[0] as Task
const t = (over: Partial<Task>): Task => ({ ...base, id: "X-1", title: "A task", state: "idle", stage: "intake", labels: [], dueSoon: false, due: undefined, priority: "none", type: "task", projectId: "a", runs: [], agent: undefined, harness: undefined, line: undefined, ...over })

const tasks: Task[] = [
  t({ id: "1", state: "waiting", projectId: "a", priority: "urgent", type: "bug", stage: "build", title: "Fix the hook", runs: [{ ...MOCK_BOARD.tasks[0].runs[0], harness: "Claude Code", status: "finished" } as never] }),
  t({ id: "2", state: "approval", projectId: "b", priority: "high", type: "feature", stage: "triage", labels: ["notch"] }),
  t({ id: "3", state: "working", projectId: "a", labels: ["hooks"], dueSoon: true, due: "Today, 23:59", stage: "build" }),
  t({ id: "4", state: "idle", projectId: "c", priority: "low", type: "chore", due: "Overdue" }),
  t({ id: "5", state: "idle", projectId: "a", stage: "done", title: "Shipped" }),
]
const board: Board = {
  ...MOCK_BOARD,
  tasks,
  projects: [
    { id: "a", name: "alpha", color: "#7C6CF0", folder: null, status: "" },
    { id: "b", name: "beta", color: "#2E9E8F", folder: null, status: "" },
    { id: "c", name: "gamma", color: "#E0803A", folder: null, status: "" },
  ],
  views: [...MOCK_BOARD.views, { id: "saved-1", name: "Hooks", icon: "saved", query: "project=a&label=hooks" }],
}
const ids = (ts: Task[]) => ts.map((x) => x.id)
const apply = (qs: string) => ids(applyBoardFilters(board, new URLSearchParams(qs)))

describe("views", () => {
  it("everything keeps all", () => expect(apply("")).toEqual(["1", "2", "3", "4", "5"]))
  it("agents keeps working", () => expect(apply("view=agents")).toEqual(["3"]))
  it("due keeps dueSoon and overdue", () => expect(apply("view=due")).toEqual(["3", "4"]))
  it("a saved view applies its stored query", () => expect(apply("view=saved-1")).toEqual(["3"]))
  it("an unknown view is everything", () => expect(apply("view=nope")).toHaveLength(5))
})

describe("categories", () => {
  it("several values in one category match any of them", () => expect(apply("project=a,b")).toEqual(["1", "2", "3", "5"]))
  it("categories combine with and", () => expect(apply("project=a&priority=urgent&type=bug")).toEqual(["1"]))
  it("combines with the view", () => expect(apply("view=agents&project=a")).toEqual(["3"]))
  it("stage, label, agent", () => {
    expect(apply("stage=triage,build")).toEqual(["1", "2", "3"])
    expect(apply("label=notch")).toEqual(["2"])
    expect(apply("agent=Claude%20Code")).toEqual(["1"])
  })
  it("runs", () => {
    expect(apply("runs=running")).toEqual(["3"])
    expect(apply("runs=waiting")).toEqual(["1"])
    expect(apply("runs=has-run")).toEqual(["1"])
    expect(apply("runs=never")).toEqual(["2", "3", "4", "5"])
  })
  it("due", () => {
    expect(apply("due=overdue")).toEqual(["4"])
    expect(apply("due=soon")).toEqual(["3"])
    expect(apply("due=none")).toEqual(["1", "2", "5"])
    expect(apply("due=soon,overdue")).toEqual(["3", "4"])
  })
  it("drops unknown values", () => expect(apply("priority=urgent,bogus")).toEqual(["1"]))
})

describe("text search", () => {
  it("matches id or title, case-insensitively", () => {
    expect(apply("q=HOOK")).toEqual(["1"])
    expect(apply("q=x-1")).toEqual([])
    expect(apply("q=5")).toEqual(["5"])
  })
})

describe("params", () => {
  it("reads filters, view and q", () => {
    const s = parseFilterState(new URLSearchParams("view=agents&project=a,b&type=bug&q=hi"), board)
    expect(s.view?.id).toBe("agents")
    expect(s.filters.project).toEqual(["a", "b"])
    expect(s.filters.type).toEqual(["bug"])
    expect(s.q).toBe("hi")
  })
  it("a saved view's filters are the state's filters", () => {
    expect(parseFilterState(new URLSearchParams("view=saved-1"), board).filters).toMatchObject({ project: ["a"], label: ["hooks"] })
  })
  it("writes a category and drops an empty one", () => {
    const p = writeCategory(new URLSearchParams("view=agents&project=a"), board, "priority", ["high", "low"])
    expect(p.get("priority")).toBe("high,low")
    expect(p.get("view")).toBe("agents")
    expect(writeCategory(p, board, "project", []).get("project")).toBeNull()
  })
  it("changing a category leaves a saved view, keeping what it filtered", () => {
    const p = writeCategory(new URLSearchParams("view=saved-1"), board, "type", ["bug"])
    expect(p.get("view")).toBeNull()
    expect(p.get("project")).toBe("a")
    expect(p.get("label")).toBe("hooks")
    expect(p.get("type")).toBe("bug")
  })
  it("clears every filter but not the layout", () => {
    const p = clearFilters(new URLSearchParams("view=agents&project=a&q=x&layout=list&task=LUNA-1"))
    expect(p.toString()).toBe("layout=list&task=LUNA-1")
  })
  it("the saved query holds the categories and the text only", () => {
    const s = parseFilterState(new URLSearchParams("view=agents&project=a,b&label=x&q=hi&layout=list"), board)
    expect(viewQuery(s)).toBe("project=a%2Cb&label=x&q=hi")
  })
})

describe("menu pieces", () => {
  const state = (qs: string) => parseFilterState(new URLSearchParams(qs), board)
  it("has the eight categories in order", () => expect(CATEGORIES).toEqual(["project", "stage", "type", "priority", "label", "agent", "runs", "due"]))
  it("offers options", () => {
    expect(categoryOptions(board, "project").map((o) => o.title)).toEqual(["alpha", "beta", "gamma"])
    expect(categoryOptions(board, "stage")).toHaveLength(8)
    expect(categoryOptions(board, "runs").map((o) => o.title)).toEqual(["Running now", "Waiting on you", "Has a run", "Never run"])
    expect(categoryOptions(board, "due").map((o) => o.title)).toEqual(["Overdue", "Due soon", "No due date"])
    expect(categoryOptions(board, "label").map((o) => o.id)).toEqual(["hooks", "notch"])
  })
  it("counts what is left with the rest applied", () => {
    const counts = optionCounts(tasks, state("project=a").filters, board)
    // Project counts ignore the project pick itself; type counts are within project a.
    expect(counts["project:b"]).toBe(1)
    expect(counts["type:bug"]).toBe(1)
    expect(counts["type:feature"]).toBe(0)
    expect(counts["runs:never"]).toBe(2)
  })
  it("names a category's value", () => {
    expect(categoryValue(state("").filters, "project", board)).toBe("Any")
    expect(categoryValue(state("project=a").filters, "project", board)).toBe("alpha")
    expect(categoryValue(state("project=a,b").filters, "project", board)).toBe("alpha, beta")
    expect(categoryValue(state("project=a,b,c").filters, "project", board)).toBe("3")
    expect(categoryValue(state("project=a,b").filters, "project", board, true)).toBe("2")
  })
  it("counts active categories and builds the tokens", () => {
    const s = state("project=a&type=bug,feature&q=hi")
    expect(activeCategories(s.filters)).toEqual(["project", "type"])
    expect(filterTokens(s, board).map((x) => [x.key, x.value])).toEqual([["Project", "alpha"], ["Type", "Bug, Feature"], ["Search", "hi"]])
  })
  it("a view is one token", () => {
    expect(filterTokens(state("view=saved-1"), board)).toEqual([expect.objectContaining({ kind: "view", key: "View", value: "Hooks" })])
  })
})

describe("title and summary", () => {
  const state = (qs: string) => parseFilterState(new URLSearchParams(qs), board)
  it("is the view's name, else the project's, else Everything", () => {
    expect(titleFor(state("view=saved-1"), board)).toBe("Hooks")
    expect(titleFor(state("project=b"), board)).toBe("beta")
    expect(titleFor(state("project=a,b"), board)).toBe("Everything")
    expect(titleFor(state(""), board)).toBe("Everything")
  })
  it("counts matches while anything filters", () => {
    expect(summaryFor(state("project=a"), board, applyBoardFilters(board, new URLSearchParams("project=a")))).toBe("2 of 4 open match")
    expect(summaryFor(state(""), board, tasks)).toBe("4 open · 2 waiting on you · 1 agent working")
  })
})
