import { describe, expect, it } from "vitest"
import type { Task } from "../../../types"
import { STAGE_GROUPS, STAGES, boardSummary, canApprove, isOverLimit, placement, tasksInStage } from "../../stages"

const task = (id: string, stage: Task["stage"], state: Task["state"] = "idle"): Task =>
  ({ id, stage, state, title: id, project: "p", priority: "none", type: "task", labels: [], criteria: [], subtasks: [] }) as unknown as Task

describe("STAGES", () => {
  it("is the eight fixed stages in order, grouped Plan · Make · Ship", () => {
    expect(STAGES.map((s) => s.id)).toEqual(["intake", "triage", "approved", "build", "verify", "evidence", "ship", "done"])
    expect(STAGE_GROUPS.map((g) => [g.name, g.stages])).toEqual([
      ["Plan", ["intake", "triage", "approved"]],
      ["Make", ["build", "verify", "evidence"]],
      ["Ship", ["ship", "done"]],
    ])
  })

  it("carries the notch's purpose line for each stage", () => {
    expect(STAGES.find((s) => s.id === "build")?.what).toBe("The agent works the criteria.")
    expect(STAGES.find((s) => s.id === "done")?.what).toBe("Merged, or ticked done. Fades after the Done window.")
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

describe("placement (the one gate for your moves)", () => {
  const p = { skipsTriage: false, skipsEvidence: false }
  const at = (stage: Task["stage"]) => task("LUNA-1", stage)

  it("lets any other stage take a card, forward or back", () => {
    expect(placement(at("triage"), "build", p)).toEqual({ ok: true, to: "build", hint: "Triage → Build" })
    expect(placement(at("verify"), "intake", p)).toEqual({ ok: true, to: "intake", hint: "Verify → Intake · back" })
  })

  it("lets a card into Approved only through Approve, from Triage", () => {
    expect(placement(at("triage"), "approved", p)).toEqual({ ok: true, to: "approved", via: "approve", hint: "Triage → Approved · approves it" })
    expect(placement(at("build"), "approved", p)).toEqual({ ok: false, hint: "Build → Approved · only Approve" })
    expect(placement(at("intake"), "approved", p).ok).toBe(false)
  })

  it("approves from Intake when the project skips Triage", () => {
    expect(placement(at("intake"), "approved", { ...p, skipsTriage: true })).toMatchObject({ ok: true, via: "approve" })
    expect(canApprove(at("intake"), { ...p, skipsTriage: true })).toBe(true)
    expect(canApprove(at("intake"), p)).toBe(false)
  })

  it("lets a card into Ship only through Looks right, or from Verify when the project skips Evidence", () => {
    expect(placement(at("evidence"), "ship", p)).toEqual({ ok: true, to: "ship", via: "looks-right", hint: "Evidence → Ship · looks right" })
    expect(placement(at("verify"), "ship", p)).toEqual({ ok: false, hint: "Verify → Ship · only Looks right" })
    expect(placement(at("verify"), "ship", { ...p, skipsEvidence: true })).toMatchObject({ ok: true, to: "ship" })
  })

  it("completes a card dropped on Done, and sends one leaving Done back to Intake", () => {
    expect(placement(at("ship"), "done", p)).toEqual({ ok: true, to: "done", hint: "Ship → Done · completes it" })
    expect(placement(at("done"), "build", p)).toEqual({ ok: true, to: "intake", hint: "Done → Intake · back" })
  })

  it("does nothing when dropped where it is", () => {
    expect(placement(at("build"), "build", p)).toEqual({ ok: false, hint: "" })
  })
})
