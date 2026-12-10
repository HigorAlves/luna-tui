import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it } from "vitest"
import { TaskClocks, TaskFocusRow, minutes, readClock } from "../../task-clocks"
import { HOOK_STATE } from "./board-fixtures"

describe("clocks", () => {
  it("reads spans and bars", () => {
    expect(minutes("1d 1h")).toBe(25 * 60)
    expect(readClock("18m of 4h").text).toBe("18m / 4h")
    expect(readClock("18m of 4h").tone).toBe("plain")
    expect(readClock("52m of 1h").tone).toBe("warn")
    expect(readClock("1h 10m of 1h").tone).toBe("over")
    expect(readClock("over by 10m")).toMatchObject({ fraction: 1, tone: "over" })
  })

  it("lists the clocks and the budget", () => {
    render(<TaskClocks task={HOOK_STATE} />)
    expect(screen.getByRole("heading", { name: "Clocks" })).toBeInTheDocument()
    expect(screen.getByRole("group", { name: "In Build: 18m / 4h" })).toBeInTheDocument()
    expect(screen.getByRole("group", { name: "Created → done: 1d 1h / 3d" })).toBeInTheDocument()
    expect(screen.getByRole("group", { name: "Budget: $1.42 of $5" })).toBeInTheDocument()
  })

  it("is not there with no clocks and no budget", () => {
    const { container } = render(<TaskClocks task={{ ...HOOK_STATE, clocks: undefined, agent: undefined }} />)
    expect(container).toBeEmptyDOMElement()
  })

  it("Focus starts a countdown, Stop ends it; Timer counts up", async () => {
    render(<TaskFocusRow task={HOOK_STATE} />)
    expect(screen.getByText("1h 10m spent")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: /Focus/ }))
    expect(screen.getByText("25:00")).toBeInTheDocument()
    expect(screen.getByText("focus on this task")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: /Stop/ }))
    await userEvent.click(screen.getByRole("button", { name: /Timer/ }))
    expect(screen.getByText("timing this task")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: /Pause/ }))
    expect(screen.getByRole("button", { name: /Resume/ })).toBeInTheDocument()
  })
})
