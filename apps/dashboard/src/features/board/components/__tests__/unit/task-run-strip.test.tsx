import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Task } from "../../../types"
import { TaskRunStrip } from "../../task-run-strip"
import { seededClient, withClient } from "./board-fixtures"

const calls = { approve: vi.fn(), looksRight: vi.fn(), hold: vi.fn(), undo: vi.fn() }
vi.mock("../../../hooks/use-board", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../../hooks/use-board")>()),
  useApprove: () => ({ mutate: calls.approve }),
  useLooksRight: () => ({ mutate: calls.looksRight }),
  useHold: () => ({ mutate: calls.hold }),
  useUndoApprove: () => ({ mutate: calls.undo }),
}))
const toast = vi.fn()
vi.mock("@hardness/ui/components/sonner", () => ({ toast: Object.assign((...a: unknown[]) => toast(...a), { error: (...a: unknown[]) => toast(...a) }) }))

const get = (id: string) => MOCK_BOARD.tasks.find((t) => t.id === id) as Task
const show = (task: Task, variant?: "inspector" | "full") => render(<TaskRunStrip task={task} variant={variant} />, { wrapper: withClient(seededClient()) })
const names = () => screen.getAllByRole("button").map((b) => b.textContent?.trim())

beforeEach(() => vi.clearAllMocks())

describe("TaskRunStrip", () => {
  it("a live run: the ring, the words, the engine, Stop and Open session", () => {
    show(get("LUNA-45"))
    expect(screen.getByText("Working")).toBeInTheDocument()
    expect(screen.getByText(/phase 3 of 5, implement · \$1\.42 of \$5/)).toBeInTheDocument()
    expect(screen.getByText("Opus 5.5")).toBeInTheDocument()
    expect(names()).toEqual(["Stop", "Open session"])
    expect(screen.getByRole("region", { name: "Run" })).toHaveClass("ring-state-working")
  })

  it("the full page leads with the harness and puts Open session first", () => {
    show(get("LUNA-45"), "full")
    expect(screen.getByText(/Claude Code is working · phase 3 of 5, implement/)).toBeInTheDocument()
    expect(names()).toEqual(["Open session", "Stop"])
  })

  it("a run waiting on you has an amber frame and no Stop", () => {
    show(get("LUNA-44"))
    expect(screen.getByRole("region", { name: "Run" })).toHaveClass("ring-state-approval")
    expect(names()).toEqual(["Open session"])
  })

  it("no run: says Not started", () => {
    show(get("LUNA-51"))
    expect(screen.getByText("Not started")).toBeInTheDocument()
  })

  it("an approvable card: Hold (only when it approves itself) and Approve", async () => {
    show(get("LUNA-48"))
    expect(names()).toEqual(["Hold", "Approve"])
    expect(screen.getByText(/Approves itself at 10:57/)).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: "Approve" }))
    expect(calls.approve).toHaveBeenCalledWith({ id: "LUNA-48" }, expect.anything())
    await userEvent.click(screen.getByRole("button", { name: "Hold" }))
    expect(calls.hold).toHaveBeenCalledWith({ id: "LUNA-48" }, expect.anything())
  })

  it("an approvable card that does not approve itself has no Hold; the full page has none either", () => {
    const task = { ...get("LUNA-48"), approvesAt: undefined }
    const { unmount } = show(task)
    expect(names()).toEqual(["Approve"])
    unmount()
    show(get("LUNA-48"), "full")
    expect(names()).toEqual(["Approve"])
  })

  it("Luna approved it: Undo and Start", async () => {
    show(get("LUNA-47"))
    expect(screen.getByText(/Approved by Luna · 10:42/)).toBeInTheDocument()
    expect(names()).toEqual(["Undo", "Start"])
    await userEvent.click(screen.getByRole("button", { name: "Undo" }))
    expect(calls.undo).toHaveBeenCalledWith({ id: "LUNA-47" }, expect.anything())
  })

  it("Evidence: Start and Looks right", async () => {
    show(get("LUNA-42"))
    expect(names()).toEqual(["Start", "Looks right"])
    await userEvent.click(screen.getByRole("button", { name: "Looks right" }))
    expect(calls.looksRight).toHaveBeenCalledWith({ id: "LUNA-42" }, expect.anything())
  })

  it("a startable card says Start, Start again after a run, Start the job for a PR to fix", async () => {
    const approved = { ...get("PAN-6"), startLine: undefined }
    const a = show(approved)
    expect(names()).toEqual(["Start"])
    await userEvent.click(screen.getByRole("button", { name: "Start" }))
    expect(toast).toHaveBeenCalledWith(expect.stringMatching(/comes later/))
    a.unmount()
    const b = show({ ...approved, runs: get("LUNA-45").runs })
    expect(names()).toEqual(["Start again"])
    b.unmount()
    show(get("LUNA-43"))
    expect(names()).toEqual(["Start the job"])
  })

  it("a project with no folder offers Pick its folder", () => {
    show({ ...get("PAN-6"), projectId: "site" })
    expect(names()).toEqual(["Pick its folder…"])
  })

  it("Intake has no Start", () => {
    show(get("LUNA-51"))
    expect(screen.queryAllByRole("button")).toHaveLength(0)
  })
})
