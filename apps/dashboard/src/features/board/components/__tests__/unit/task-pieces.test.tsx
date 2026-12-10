import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it } from "vitest"
import { TaskChanges } from "../../task-changes"
import { TaskDescription } from "../../task-description"
import { TaskRuns } from "../../task-runs"
import { TaskTitle } from "../../task-title"
import { HOOK_STATE } from "./board-fixtures"

describe("TaskDescription", () => {
  it("clamps to three lines in the inspector and edits on click", async () => {
    render(<TaskDescription text="First line" clamp />)
    expect(screen.getByText("First line")).toHaveClass("line-clamp-3")
    await userEvent.click(screen.getByRole("button", { name: /Edit the description/ }))
    const box = screen.getByRole("textbox", { name: "Description" })
    await userEvent.clear(box)
    await userEvent.type(box, "Second")
    await userEvent.tab()
    expect(screen.getByText("Second")).toBeInTheDocument()
  })

  it("Esc cancels the edit", async () => {
    render(<TaskDescription text="Keep me" />)
    await userEvent.click(screen.getByRole("button", { name: /Edit the description/ }))
    await userEvent.type(screen.getByRole("textbox", { name: "Description" }), " not{Escape}")
    expect(screen.getByText("Keep me")).toBeInTheDocument()
  })

  it("invites a description when there is none", () => {
    render(<TaskDescription />)
    expect(screen.getByRole("button", { name: "Add a description" })).toBeInTheDocument()
  })
})

describe("TaskTitle", () => {
  it("edits on click, Enter keeps it", async () => {
    render(<TaskTitle title="Old" />)
    await userEvent.click(screen.getByRole("button", { name: "Old" }))
    const box = screen.getByRole("textbox", { name: "Title" })
    await userEvent.clear(box)
    await userEvent.type(box, "New{Enter}")
    expect(screen.getByRole("button", { name: "New" })).toBeInTheDocument()
  })
})

describe("TaskRuns and TaskChanges", () => {
  it("lists runs, and offers Start another run when asked", async () => {
    let started = 0
    render(<TaskRuns runs={HOOK_STATE.runs} onStartAnother={() => started++} />)
    expect(screen.getByText("Run 1 · triage")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: "Start another run" }))
    expect(started).toBe(1)
  })

  it("says so with no runs or changes", () => {
    render(
      <>
        <TaskRuns runs={[]} />
        <TaskChanges changes={[]} />
      </>,
    )
    expect(screen.getByText("No runs yet.")).toBeInTheDocument()
    expect(screen.getByText("No files changed by its runs yet.")).toBeInTheDocument()
  })

  it("sums the changes", () => {
    render(<TaskChanges changes={HOOK_STATE.changes} />)
    expect(screen.getByText("3 files", { exact: false })).toBeInTheDocument()
    expect(screen.getByText("+192")).toBeInTheDocument()
  })
})
