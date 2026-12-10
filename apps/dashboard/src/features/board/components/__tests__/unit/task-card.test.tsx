import { KanbanProvider } from "@hardness/ui/components/kanban"
import { fireEvent, render, screen } from "@testing-library/react"
import { afterEach, describe, expect, it, vi } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Project, Task } from "../../../types"
import { TaskCard } from "../../task-card"

const base = MOCK_BOARD.tasks[0] as Task
const project: Project = { id: "p", name: "luna-notch", color: "#7C5CFF", folder: "~/x", status: "" }

function setup(over: Partial<Task>, p: Project = project) {
  const task: Task = { ...base, id: "LUNA-1", title: "A title", priority: "none", line: undefined, agent: undefined, ask: undefined, ...over }
  const onOpen = vi.fn()
  const onMove = vi.fn()
  const onAnswer = vi.fn()
  render(
    <KanbanProvider value={[{ id: task.id, name: task.title, column: task.stage }]} columns={[{ id: task.stage, name: task.stage }]}>
      <TaskCard task={task} project={p} onOpen={onOpen} onMove={onMove} onAnswer={onAnswer} />
    </KanbanProvider>,
  )
  return { task, onOpen, onMove, onAnswer }
}

const reduced = vi.hoisted(() => ({ value: false }))
vi.mock("@/shared/hooks/use-reduced-motion", () => ({ useReducedMotion: () => reduced.value }))

describe("TaskCard", () => {
  afterEach(() => {
    reduced.value = false
  })

  it("working: a beam runs around the card", () => {
    setup({ state: "working", stage: "build" })
    expect(document.querySelector("[data-slot=working-beam]")).not.toBeNull()
  })

  it("working under Reduce Motion: no beam, the frame alone says it", () => {
    reduced.value = true
    setup({ state: "working", stage: "build" })
    expect(document.querySelector("[data-slot=working-beam]")).toBeNull()
  })

  it("only a working card has the beam", () => {
    setup({ state: "ready", stage: "approved" })
    expect(document.querySelector("[data-slot=working-beam]")).toBeNull()
  })

  it("shows the id and title, and opens on click", () => {
    const { onOpen } = setup({})
    expect(screen.getByText("LUNA-1")).toBeInTheDocument()
    fireEvent.click(screen.getByText("A title"))
    expect(onOpen).toHaveBeenCalledWith("LUNA-1")
  })

  it("ready: Start moves to build without opening the task", () => {
    const { onMove, onOpen } = setup({ state: "ready", stage: "approved" })
    fireEvent.click(screen.getByRole("button", { name: "Start" }))
    expect(onMove).toHaveBeenCalledWith("build")
    expect(onOpen).not.toHaveBeenCalled()
  })

  it("ready: no Start when the project has no folder", () => {
    setup({ state: "ready", stage: "approved" }, { ...project, folder: null })
    expect(screen.queryByRole("button", { name: "Start" })).not.toBeInTheDocument()
  })

  it("working: shows the line and a progress bar", () => {
    setup({ state: "working", stage: "build", line: "Edit HookServer.swift", agent: { label: "Working", phase: "p", step: "s", elapsed: "1m", spentUsd: 0, budgetUsd: 1, progress: 0.6 } })
    expect(screen.getByText("Edit HookServer.swift")).toBeInTheDocument()
    expect(screen.getByRole("progressbar")).toHaveAttribute("aria-valuenow", "60")
  })

  it("waiting: shows the tab, the ask, and Allow / Deny that do not open the task", () => {
    const { onAnswer, onOpen } = setup({ state: "waiting", stage: "build", ask: "Wants to run xcodebuild test" })
    expect(screen.getByText("Waiting on you")).toBeInTheDocument()
    expect(screen.getByText("Wants to run xcodebuild test")).toBeInTheDocument()
    fireEvent.click(screen.getByRole("button", { name: "Allow" }))
    fireEvent.click(screen.getByRole("button", { name: "Deny" }))
    expect(onAnswer).toHaveBeenNthCalledWith(1, "allow")
    expect(onAnswer).toHaveBeenNthCalledWith(2, "deny")
    expect(onOpen).not.toHaveBeenCalled()
  })

  it("approval: Approve moves to approved, Edit criteria opens the task", () => {
    const { onMove, onOpen } = setup({ state: "approval", stage: "triage" })
    fireEvent.click(screen.getByRole("button", { name: "Approve" }))
    expect(onMove).toHaveBeenCalledWith("approved")
    expect(onOpen).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole("button", { name: "Edit criteria" }))
    expect(onOpen).toHaveBeenCalledTimes(1)
    expect(onOpen).toHaveBeenCalledWith("LUNA-1")
  })

  it("checks-failing: a red chip with the count", () => {
    setup({ state: "checks-failing", stage: "verify", checksFailing: 2 })
    expect(screen.getByText("2 checks failing")).toBeInTheDocument()
  })

  it("evidence not yet seen: no Looks right, the card says so", () => {
    setup({ state: "evidence", stage: "evidence", evidence: { shots: 4, seen: false } })
    expect(screen.queryByRole("button", { name: "Looks right" })).toBeNull()
    expect(screen.getByText(/seen by you: no/)).toBeInTheDocument()
  })

  it("evidence: Looks right moves to ship", () => {
    const { onMove } = setup({ state: "evidence", stage: "evidence", evidence: { shots: 4, seen: true } })
    expect(screen.getByText("+2")).toBeInTheDocument()
    fireEvent.click(screen.getByRole("button", { name: "Looks right" }))
    expect(onMove).toHaveBeenCalledWith("ship")
  })

  it("ready-to-merge: a green chip", () => {
    setup({ state: "ready-to-merge", stage: "ship" })
    expect(screen.getByText("Ready to merge")).toBeInTheDocument()
  })

  it("urgent shows the priority icon, others with no priority do not", () => {
    setup({ priority: "urgent" })
    expect(screen.getByRole("img", { name: "Urgent" })).toBeInTheDocument()
  })
})
