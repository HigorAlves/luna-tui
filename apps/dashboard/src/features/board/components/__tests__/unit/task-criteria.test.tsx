import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it } from "vitest"
import { TaskCriteria } from "../../task-criteria"
import { HOOK_STATE } from "./board-fixtures"

describe("TaskCriteria", () => {
  it("counts the ticked criteria and updates when one is ticked", async () => {
    render(<TaskCriteria criteria={HOOK_STATE.criteria} />)
    expect(screen.getByRole("heading", { name: "Acceptance criteria" })).toBeInTheDocument()
    expect(screen.getByText("3 of 4")).toBeInTheDocument()
    const open = screen.getByRole("checkbox", { name: "Stale cards are put away after the session ends" })
    expect(open).not.toBeChecked()
    await userEvent.click(open)
    expect(open).toBeChecked()
    expect(screen.getByText("4 of 4")).toBeInTheDocument()
  })

  it("does not strike a met criterion, and shows where it was proven", () => {
    render(<TaskCriteria criteria={HOOK_STATE.criteria} />)
    expect(screen.getByText("Terminal Yes closes the notch card")).not.toHaveClass("line-through")
    expect(screen.getByText("passed in Verify")).toBeInTheDocument()
  })

  it("adds and removes a criterion", async () => {
    render(<TaskCriteria criteria={HOOK_STATE.criteria} />)
    await userEvent.type(screen.getByRole("textbox", { name: "Add a criterion" }), "It survives sleep{Enter}")
    expect(screen.getByRole("checkbox", { name: "It survives sleep" })).toBeInTheDocument()
    expect(screen.getByText("3 of 5")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: "Remove: It survives sleep" }))
    expect(screen.queryByRole("checkbox", { name: "It survives sleep" })).not.toBeInTheDocument()
  })

  it("offers Suggest more once there are criteria", () => {
    render(<TaskCriteria criteria={HOOK_STATE.criteria} />)
    expect(screen.getByRole("button", { name: "Suggest more" })).toBeInTheDocument()
  })

  it("with none, offers to write them from the description, off without one", () => {
    const { rerender } = render(<TaskCriteria criteria={[]} description="Make it stop." />)
    expect(screen.getByRole("button", { name: "Write them from the description" })).toBeEnabled()
    expect(screen.queryByRole("button", { name: "Suggest more" })).not.toBeInTheDocument()
    rerender(<TaskCriteria criteria={[]} />)
    expect(screen.getByRole("button", { name: "Write them from the description" })).toBeDisabled()
  })
})
