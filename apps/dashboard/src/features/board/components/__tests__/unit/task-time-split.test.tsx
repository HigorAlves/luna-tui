import { render, screen } from "@testing-library/react"
import { describe, expect, it } from "vitest"
import { TaskTimeSplit } from "../../task-time-split"
import { HOOK_STATE } from "./board-fixtures"

describe("TaskTimeSplit", () => {
  it("sizes each segment by its share", () => {
    const { container } = render(<TaskTimeSplit split={HOOK_STATE.timeSplit!} />)
    const widths = [...container.querySelectorAll<HTMLElement>("[data-kind]")].map((el) => [el.dataset.kind, el.style.width])
    expect(widths).toEqual([
      ["agents", "3.5%"],
      ["you", "22.5%"],
      ["waiting", "72%"],
      ["other", "2%"],
    ])
  })

  it("names the total and the legend", () => {
    render(<TaskTimeSplit split={HOOK_STATE.timeSplit!} />)
    expect(screen.getByText("1d 1h")).toBeInTheDocument()
    expect(screen.getByText("since Tue 09:12")).toBeInTheDocument()
    expect(screen.getByText("agents 53m")).toBeInTheDocument()
    expect(screen.getByText("waiting for Start 18h")).toBeInTheDocument()
    expect(screen.queryByText("other")).not.toBeInTheDocument()
  })
})
