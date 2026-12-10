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
})
