import { describe, expect, it } from "vitest"
import type { Task } from "../../../types"
import { STAGE_GROUPS, STAGES, boardSummary, isOverLimit, tasksInStage } from "../../stages"

const task = (id: string, stage: Task["stage"], state: Task["state"] = "idle"): Task =>
  ({ id, stage, state, title: id, project: "p", priority: "none", type: "task", labels: [], criteria: [], subtasks: [] }) as unknown as Task

describe("STAGES", () => {
  it("is the eight fixed stages in order, grouped Plan · Make · Ship", () => {
    expect(STAGES.map((s) => s.id)).toEqual(["intake", "triage", "approved", "build", "verify", "evidence", "ship", "done"])
    expect(STAGE_GROUPS.map((g) => [g.name, g.stages])).toEqual([
      ["Plan", ["intake", "triage", "approved"]],
      ["Make", ["build", "verify", "evidence"]],
      ["Ship", ["ship"]],
    ])
  })

  it("puts your gates only on Triage → Approved, Approved → Build and Evidence → Ship", () => {
    expect(STAGES.filter((s) => s.gateOut).map((s) => [s.id, s.gateOut])).toEqual([
      ["triage", "Approve"],
      ["approved", "Start"],
      ["evidence", "Looks right"],
    ])
  })
})

describe("board helpers", () => {
  const tasks = [task("a", "build", "working"), task("b", "build", "waiting"), task("c", "intake"), task("d", "build", "waiting")]

  it("lists a stage's tasks in board order", () => {
    expect(tasksInStage(tasks, "build").map((t) => t.id)).toEqual(["a", "b", "d"])
  })

  it("flags a stage past its limit, never Intake or Done", () => {
    expect(isOverLimit(3, 3)).toBe(false)
    expect(isOverLimit(4, 3)).toBe(true)
    expect(isOverLimit(9, undefined)).toBe(false)
  })

  it("summarises open work, what waits on you (asks and approvals) and agents working", () => {
    expect(boardSummary([...tasks, task("e", "done"), task("f", "triage", "approval")])).toBe(
      "5 open · 3 waiting on you · 1 agent working",
    )
  })
})
