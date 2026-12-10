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

  it("marks a task's evidence seen", async () => {
    expect((await service.markEvidenceSeen("LUNA-42")).evidence).toEqual({ shots: 4, seen: true })
  })
})
