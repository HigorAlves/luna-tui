import { fireEvent, render, screen, waitFor } from "@testing-library/react"
import { describe, expect, it } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Project, Task } from "../../../types"
import { CardContextMenu, reachableStages } from "../../card-context-menu"
import { spyActions } from "./card-test-helpers"
import "./test-utils"

const base = MOCK_BOARD.tasks.find((t) => t.stage === "intake") as Task
const project: Project = { id: "p", name: "luna-notch", color: "#7C5CFF", folder: "~/x", status: "" }
const other: Project = { id: "q", name: "site", color: "#E0803A", folder: null, status: "" }
const mk = (over: Partial<Task>): Task => ({ ...base, id: "LUNA-1", projectId: "p", runs: [], agent: undefined, pr: undefined, state: "idle", criteria: [], ...over })

function open(task: Task, p: Project | undefined = project) {
  const actions = spyActions()
  delete (actions as { saveAsTemplate?: unknown }).saveAsTemplate
  render(
    <CardContextMenu task={task} project={p} projects={[project, other]} actions={actions}>
      <div data-testid="card" data-kanban-card={task.id} tabIndex={0}>
        card
      </div>
    </CardContextMenu>,
  )
  fireEvent.contextMenu(screen.getByTestId("card"))
  return actions
}

const items = () => screen.queryAllByRole("menuitem").map((i) => i.textContent)

describe("reachableStages", () => {
  it("never offers Approved or Ship to a card that can't go through the gate", () => {
    expect(reachableStages(mk({ stage: "build" }), project)).toEqual(["intake", "triage", "verify", "evidence", "done"])
  })

  it("Triage can go to Approved, Evidence to Ship", () => {
    expect(reachableStages(mk({ stage: "triage" }), project)).toContain("approved")
    expect(reachableStages(mk({ stage: "evidence" }), project)).toContain("ship")
  })

  it("Done goes only back to Intake", () => {
    expect(reachableStages(mk({ stage: "done" }), project)).toEqual(["intake"])
  })
})

describe("CardContextMenu", () => {
  it("an Intake card: the common items only", async () => {
    open(mk({ stage: "intake" }))
    await waitFor(() => expect(screen.getAllByRole("menuitem").length).toBeGreaterThan(3))
    const labels = items()
    expect(labels).toEqual(expect.arrayContaining(["Mark as done", "Open card", "Open full page", "Duplicate", "Delete"]))
    expect(labels).not.toContain("Approve")
    expect(labels).not.toContain("Looks right")
    expect(labels).not.toContain("Start")
    expect(labels).not.toContain("Open pull request")
    expect(labels).not.toContain("Save as template")
  })

  it("Triage: Approve", async () => {
    const actions = open(mk({ stage: "triage" }))
    fireEvent.click(await screen.findByRole("menuitem", { name: "Approve" }))
    expect(actions.approve).toHaveBeenCalled()
  })

  it("Approved with a folder: Start, not Open session", async () => {
    open(mk({ stage: "approved", state: "ready" }))
    await screen.findByRole("menuitem", { name: "Start" })
    expect(items()).not.toContain("Open session")
  })

  it("a card with a run: Open session", async () => {
    const actions = open(mk({ stage: "build", state: "working", runs: [{ id: "r", label: "r", harness: "c", model: "m", status: "running", startedAt: "", duration: "", costUsd: 0 }] }))
    fireEvent.click(await screen.findByRole("menuitem", { name: "Open session" }))
    expect(actions.openSession).toHaveBeenCalled()
  })

  it("Evidence: Looks right; with a PR: Open pull request", async () => {
    open(mk({ stage: "evidence", pr: { number: 4, status: "ok" } }))
    await screen.findByRole("menuitem", { name: "Looks right" })
    expect(items()).toContain("Open pull request")
  })

  it("a done card reads Mark as not done", async () => {
    const actions = open(mk({ stage: "done" }))
    fireEvent.click(await screen.findByRole("menuitem", { name: "Mark as not done" }))
    expect(actions.setDone).toHaveBeenCalledWith(expect.objectContaining({ id: "LUNA-1" }), false)
  })

  it("Delete calls remove", async () => {
    const actions = open(mk({}))
    fireEvent.click(await screen.findByRole("menuitem", { name: "Delete" }))
    expect(actions.remove).toHaveBeenCalled()
  })

  it("Save as template appears once the board can save one", async () => {
    const actions = spyActions()
    render(
      <CardContextMenu task={mk({})} project={project} projects={[project]} actions={actions}>
        <div data-testid="card" data-kanban-card="x" tabIndex={0}>
          card
        </div>
      </CardContextMenu>,
    )
    fireEvent.contextMenu(screen.getByTestId("card"))
    await screen.findByRole("menuitem", { name: "Save as template" })
  })

  it("the menu key opens it from the keyboard", async () => {
    const actions = spyActions()
    render(
      <CardContextMenu task={mk({})} project={project} projects={[project]} actions={actions}>
        <div data-testid="card" data-kanban-card="x" tabIndex={0}>
          card
        </div>
      </CardContextMenu>,
    )
    fireEvent.keyDown(screen.getByTestId("card"), { key: "F10", shiftKey: true })
    await screen.findByRole("menuitem", { name: "Delete" })
  })
})
