import { describe, expect, it } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Task } from "../../../types"
import { DEFAULT_DISPLAY, groupTasks, inDoneWindow, orderTasks, parseDisplay, writeDisplay } from "../../display"

const t = (over: Partial<Task>): Task => ({ ...(MOCK_BOARD.tasks[0] as Task), ...over })

describe("display settings in the URL", () => {
  it("defaults to the notch's: board, by stage, priority then yours, this week, runs on, cost off", () => {
    expect(parseDisplay(new URLSearchParams())).toEqual(DEFAULT_DISPLAY)
    expect(DEFAULT_DISPLAY).toMatchObject({ layout: "board", groupBy: "stage", order: "priority-then-yours", doneShown: "week", runsOnCards: true, cost: false })
    expect(DEFAULT_DISPLAY.onCards).toEqual(["id", "type", "priority", "agent", "pr", "labels", "estimate", "project"])
  })

  it("round-trips through the URL, writing only what differs from the default", () => {
    const next = writeDisplay(new URLSearchParams("view=agents"), { ...DEFAULT_DISPLAY, layout: "list", groupBy: "project", cost: true })
    expect(next.toString()).toBe("view=agents&layout=list&group=project&cost=1")
    expect(parseDisplay(next)).toMatchObject({ layout: "list", groupBy: "project", cost: true, order: "priority-then-yours" })
    expect(writeDisplay(next, DEFAULT_DISPLAY).toString()).toBe("view=agents")
  })

  it("ignores values it doesn't know", () => {
    expect(parseDisplay(new URLSearchParams("group=nope&order=x&done=y"))).toEqual(DEFAULT_DISPLAY)
  })
})

describe("orderTasks", () => {
  const tasks = [t({ id: "a", priority: "low" }), t({ id: "b", priority: "urgent" }), t({ id: "c", priority: "none" }), t({ id: "d", priority: "urgent" })]
  it("puts priority first and keeps your order within a priority", () => {
    expect(orderTasks(tasks, "priority-then-yours").map((x) => x.id)).toEqual(["b", "d", "a", "c"])
  })
  it("keeps your order when manual", () => {
    expect(orderTasks(tasks, "manual").map((x) => x.id)).toEqual(["a", "b", "c", "d"])
  })
})

describe("groupTasks", () => {
  const tasks = [t({ id: "a", stage: "intake", projectId: "pandacode" }), t({ id: "b", stage: "build", projectId: "" }), t({ id: "c", stage: "build", labels: ["hooks"] })]

  it("by stage: the eight stages, writable", () => {
    const g = groupTasks(tasks, "stage", MOCK_BOARD.projects)
    expect(g.readOnly).toBe(false)
    expect(g.columns.map((c) => c.id)).toEqual(["intake", "triage", "approved", "build", "verify", "evidence", "ship", "done"])
    expect(g.columns.find((c) => c.id === "build")?.tasks.map((x) => x.id)).toEqual(["b", "c"])
  })

  it("by project: one column per project, then No project, read-only", () => {
    const g = groupTasks(tasks, "project", MOCK_BOARD.projects)
    expect(g.readOnly).toBe(true)
    expect(g.columns.map((c) => c.title)).toEqual(["luna-notch", "pandacode", "site", "No project"])
    expect(g.columns.at(-1)?.tasks.map((x) => x.id)).toEqual(["b"])
  })

  it("by priority: Urgent to No priority", () => {
    expect(groupTasks(tasks, "priority", MOCK_BOARD.projects).columns.map((c) => c.title)).toEqual(["Urgent", "High", "Medium", "Low", "No priority"])
  })

  it("by label: one per label in use, then No label", () => {
    expect(groupTasks(tasks, "label", MOCK_BOARD.projects).columns.map((c) => c.title)).toEqual(["hooks", "No label"])
  })
})

describe("inDoneWindow", () => {
  const now = new Date("2026-12-10T12:00:00Z")
  it("this week keeps the last 7 days, all keeps every one, none keeps nothing", () => {
    const recent = t({ stage: "done", doneAt: "2026-12-08T10:00:00Z" })
    const old = t({ stage: "done", doneAt: "2026-11-20T10:00:00Z" })
    expect([recent, old].filter((x) => inDoneWindow(x, "week", now))).toEqual([recent])
    expect([recent, old].filter((x) => inDoneWindow(x, "all", now))).toHaveLength(2)
    expect([recent, old].filter((x) => inDoneWindow(x, "none", now))).toHaveLength(0)
  })
  it("never hides an open card", () => {
    expect(inDoneWindow(t({ stage: "build" }), "none", now)).toBe(true)
  })
})
