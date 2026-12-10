import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it } from "vitest"
import { TaskSubtasks } from "../../task-subtasks"
import { HOOK_STATE } from "./board-fixtures"

describe("TaskSubtasks", () => {
  it("counts and toggles; a done one is struck through", async () => {
    render(<TaskSubtasks subtasks={HOOK_STATE.subtasks} />)
    expect(screen.getByText("1 of 3")).toBeInTheDocument()
    expect(screen.getByText("Trace PermissionRequest to PostToolUse")).toHaveClass("line-through")
    await userEvent.click(screen.getByRole("checkbox", { name: "Release on SessionEnd" }))
    expect(screen.getByText("2 of 3")).toBeInTheDocument()
  })

  it("adds a subtask from the always-there field", async () => {
    render(<TaskSubtasks subtasks={HOOK_STATE.subtasks} />)
    await userEvent.type(screen.getByRole("textbox", { name: "Add a subtask" }), "Write the docs{Enter}")
    expect(screen.getByRole("checkbox", { name: "Write the docs" })).toBeInTheDocument()
    expect(screen.getByText("1 of 4")).toBeInTheDocument()
    expect(screen.getByRole("textbox", { name: "Add a subtask" })).toHaveValue("")
  })

  it("draws the meter only when asked", () => {
    const { rerender } = render(<TaskSubtasks subtasks={HOOK_STATE.subtasks} />)
    expect(screen.queryByTestId("subtasks-meter")).not.toBeInTheDocument()
    rerender(<TaskSubtasks subtasks={HOOK_STATE.subtasks} meter />)
    expect(screen.getByTestId("subtasks-meter")).toBeInTheDocument()
  })
})
