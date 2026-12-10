import { beforeEach, describe, expect, it } from "vitest"
import { createBoardService } from "../../board-service"

describe("board service (in memory)", () => {
  let service: ReturnType<typeof createBoardService>
  beforeEach(() => {
    service = createBoardService({ latencyMs: 0 })
  })

  it("returns the canvas board: 13 open tasks and 12 done", async () => {
    const board = await service.getBoard()
    expect(board.tasks.filter((t) => t.stage !== "done")).toHaveLength(13)
    expect(board.tasks.filter((t) => t.stage === "done")).toHaveLength(12)
  })

  it("finds a task by id, and null for an unknown one", async () => {
    expect((await service.getTask("LUNA-45"))?.title).toBe("Hook state hardening")
    expect(await service.getTask("NOPE-1")).toBeNull()
  })

  it("moves a task to another stage and keeps the move", async () => {
    await service.moveTask("LUNA-51", "triage")
    expect((await service.getTask("LUNA-51"))?.stage).toBe("triage")
  })

  it("never shares state between services, so tests and reloads start clean", async () => {
    await service.moveTask("LUNA-51", "triage")
    expect((await createBoardService({ latencyMs: 0 }).getTask("LUNA-51"))?.stage).toBe("intake")
  })

  it("creates a task in Intake with the next id for its project", async () => {
    const created = await service.createTask({ title: "New one", projectId: "pandacode", labels: ["x"] })
    expect(created).toMatchObject({ id: "PAN-9", stage: "intake", title: "New one", labels: ["x"] })
    expect((await service.getBoard()).tasks.some((t) => t.id === "PAN-9")).toBe(true)
  })

  it("answers an agent's ask: Allow lets it go on, Deny tells it no; either way the ask is gone", async () => {
    const allowed = await service.answerAgent("LUNA-44", "allow")
    expect(allowed).toMatchObject({ state: "working", ask: undefined, line: "Allowed: run xcodebuild test" })
    const other = createBoardService({ latencyMs: 0 })
    expect(await other.answerAgent("LUNA-44", "deny")).toMatchObject({ state: "working", ask: undefined, line: "Denied: run xcodebuild test" })
  })

  it("refuses to answer a task that asks nothing", async () => {
    await expect(service.answerAgent("LUNA-45", "allow")).rejects.toThrow("LUNA-45 asks nothing")
  })

  it("moves only through the gate: refuses Build → Approved, sends a card leaving Done to Intake", async () => {
    await expect(service.moveTask("LUNA-45", "approved")).rejects.toThrow("Build → Approved · only Approve")
    expect((await service.moveTask("LUNA-28", "build")).stage).toBe("intake")
  })

  it("approves from Triage, and dropping on Approved approves", async () => {
    expect((await service.approve("LUNA-48")).stage).toBe("approved")
    await expect(service.approve("LUNA-51")).rejects.toThrow("LUNA-51 can't be approved")
  })

  it("Looks right takes an Evidence card to Ship", async () => {
    expect((await service.looksRight("LUNA-42")).stage).toBe("ship")
  })

  it("marks done and not done: done stamps the time, not done goes back to Intake", async () => {
    const done = await service.setDone("LUNA-51", true)
    expect(done.stage).toBe("done")
    expect(done.doneAt).toBeTruthy()
    expect((await service.setDone("LUNA-51", false)).stage).toBe("intake")
  })

  it("deletes and restores a task in its place", async () => {
    const before = (await service.getBoard()).tasks.map((t) => t.id)
    const removed = await service.deleteTasks(["LUNA-52", "PAN-8"])
    expect((await service.getBoard()).tasks.some((t) => t.id === "LUNA-52")).toBe(false)
    await service.restoreTasks(removed)
    expect((await service.getBoard()).tasks.map((t) => t.id)).toEqual(before)
  })

  it("sets priority and project, and duplicates a task in Intake", async () => {
    expect((await service.setPriority("LUNA-51", "high")).priority).toBe("high")
    expect((await service.setProject("LUNA-51", "pandacode")).projectId).toBe("pandacode")
    const copy = await service.duplicate("LUNA-45")
    expect(copy).toMatchObject({ stage: "intake", title: "Hook state hardening", state: "idle" })
    expect(copy.id).not.toBe("LUNA-45")
  })

  it("Hold stops an auto-approval; Undo takes Luna's approval back to Triage", async () => {
    expect((await service.hold("LUNA-48")).approvesAt).toBeUndefined()
    await service.approve("LUNA-48")
    expect((await service.undoApprove("LUNA-47")).stage).toBe("triage")
  })

  it("saves a view under a free name and deletes it", async () => {
    const view = await service.saveView("Bugs", "type=bug")
    expect((await service.getBoard()).views.at(-1)).toEqual(view)
    await expect(service.saveView("Everything", "x=1")).rejects.toThrow("“Everything” is taken")
    await service.deleteView(view.id)
    expect((await service.getBoard()).views.some((v) => v.id === view.id)).toBe(false)
  })
})
