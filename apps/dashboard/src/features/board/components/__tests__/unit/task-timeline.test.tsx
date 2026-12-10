import { render, screen, within } from "@testing-library/react"
import { describe, expect, it } from "vitest"
import { TaskTimeline } from "../../task-timeline"
import { HOOK_STATE } from "./board-fixtures"

describe("TaskTimeline", () => {
  it("marks past, now and next stages", () => {
    render(<TaskTimeline stages={HOOK_STATE.timeline} mode="stages" />)
    const items = screen.getAllByRole("listitem").filter((li) => li.dataset.status)
    expect(items.map((li) => li.dataset.status)).toEqual(["past", "past", "past", "now", "next", "next"])
    const now = items[3]!
    expect(now).toHaveAttribute("aria-current", "step")
    expect(within(now).getByText("18m of 4h")).toBeInTheDocument()
    expect(screen.getByText("when the PR is found")).toBeInTheDocument()
    expect(screen.getByText("Evidence · Ship · Done")).toBeInTheDocument()
  })

  it("notes the time spent waiting on you", () => {
    render(<TaskTimeline stages={HOOK_STATE.timeline} mode="stages" />)
    expect(screen.getByText("5h 37m waiting on you")).toBeInTheDocument()
  })

  it("opens the current stage in Stages and lists every event in Everything", () => {
    const { rerender } = render(<TaskTimeline stages={HOOK_STATE.timeline} mode="stages" />)
    expect(screen.getByText("Phase 1, plan: done")).toBeInTheDocument()
    expect(screen.queryByText(/Captured from the notch/)).toBeInTheDocument() // past stages keep their summary line
    rerender(<TaskTimeline stages={HOOK_STATE.timeline} mode="everything" />)
    expect(screen.getByText("Phase 2, tests: 4 failing as expected")).toBeInTheDocument()
    expect(screen.getByText("now")).toBeInTheDocument()
  })

  it("is quiet when there is no history", () => {
    render(<TaskTimeline stages={[]} mode="stages" />)
    expect(screen.getByText("No history yet")).toBeInTheDocument()
  })
})
