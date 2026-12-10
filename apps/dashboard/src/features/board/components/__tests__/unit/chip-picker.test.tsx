import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it, vi } from "vitest"
import { ChipPicker } from "../../chip-picker"
import { HIDDEN } from "./test-utils"

const OPTIONS = [
  { value: "urgent", label: "Urgent", shortcut: "1" },
  { value: "high", label: "High", shortcut: "2" },
  { value: "none", label: "No priority", shortcut: "0" },
]

function setup(onChange = vi.fn()) {
  render(<ChipPicker label="Priority" valueLabel="High" value="high" options={OPTIONS} onChange={onChange} />)
  return onChange
}

describe("ChipPicker", () => {
  it("shows its label and value on the chip", () => {
    setup()
    expect(screen.getByRole("button", { name: "Priority: High" })).toBeInTheDocument()
  })

  it("opens a list of options and picks one by click", async () => {
    const user = userEvent.setup()
    const onChange = setup()
    await user.click(screen.getByRole("button", { name: "Priority: High" }))
    expect(screen.getAllByRole("option", HIDDEN)).toHaveLength(3)
    await user.click(screen.getByRole("option", { name: /urgent/i, ...HIDDEN }))
    expect(onChange).toHaveBeenCalledWith("urgent")
  })

  it("picks by number shortcut and closes", async () => {
    const user = userEvent.setup()
    const onChange = setup()
    await user.click(screen.getByRole("button", { name: "Priority: High" }))
    await user.keyboard("0")
    expect(onChange).toHaveBeenCalledWith("none")
    expect(screen.queryByRole("option", HIDDEN)).not.toBeInTheDocument()
  })

  it("moves with the arrow keys and picks with Enter", async () => {
    const user = userEvent.setup()
    const onChange = setup()
    await user.click(screen.getByRole("button", { name: "Priority: High" }))
    await user.keyboard("{ArrowDown}{Enter}")
    expect(onChange).toHaveBeenCalledWith("none")
  })

  it("marks the current value as selected", async () => {
    const user = userEvent.setup()
    setup()
    await user.click(screen.getByRole("button", { name: "Priority: High" }))
    expect(screen.getByRole("option", { name: /^High/, ...HIDDEN })).toHaveAttribute("aria-selected", "true")
  })
})
