import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it } from "vitest"
import { TaskCriteria } from "../../task-criteria"
import { HOOK_STATE } from "./board-fixtures"

describe("TaskCriteria", () => {
  it("counts the ticked criteria and updates when one is ticked", async () => {
    render(<TaskCriteria criteria={HOOK_STATE.criteria} />)
    expect(screen.getByText("3 of 4")).toBeInTheDocument()
    const open = screen.getByRole("checkbox", { name: "Stale cards are put away after the session ends" })
    expect(open).not.toBeChecked()
    await userEvent.click(open)
    expect(open).toBeChecked()
    expect(screen.getByText("4 of 4")).toBeInTheDocument()
    await userEvent.click(open)
    expect(screen.getByText("3 of 4")).toBeInTheDocument()
  })

  it("shows where a criterion was proven", () => {
    render(<TaskCriteria criteria={HOOK_STATE.criteria} />)
    expect(screen.getByText("passed in Verify")).toBeInTheDocument()
  })

  it("says so quietly when there are none", () => {
    render(<TaskCriteria criteria={[]} />)
    expect(screen.getByText("No criteria yet")).toBeInTheDocument()
  })
})
