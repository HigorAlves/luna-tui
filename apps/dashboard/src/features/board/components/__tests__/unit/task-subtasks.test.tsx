import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it } from "vitest"
import { TaskSubtasks } from "../../task-subtasks"
import { HOOK_STATE } from "./board-fixtures"

describe("TaskSubtasks", () => {
  it("counts and toggles", async () => {
    render(<TaskSubtasks subtasks={HOOK_STATE.subtasks} />)
    expect(screen.getByText("1 of 3")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("checkbox", { name: "Release on SessionEnd" }))
    expect(screen.getByText("2 of 3")).toBeInTheDocument()
  })

  it("adds a subtask locally", async () => {
    render(<TaskSubtasks subtasks={HOOK_STATE.subtasks} allowAdd />)
    await userEvent.click(screen.getByRole("button", { name: "Add a subtask" }))
    await userEvent.type(screen.getByRole("textbox", { name: "New subtask" }), "Write the docs{Enter}")
    expect(screen.getByRole("checkbox", { name: "Write the docs" })).toBeInTheDocument()
    expect(screen.getByText("1 of 4")).toBeInTheDocument()
  })
})
