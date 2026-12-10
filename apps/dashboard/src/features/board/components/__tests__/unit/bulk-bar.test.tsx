import { fireEvent, render, screen } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import { BulkBar } from "../../bulk-bar"
import "./test-utils"

function show(count = 3) {
  const props = { onComplete: vi.fn(), onMove: vi.fn(), onDelete: vi.fn(), onClear: vi.fn() }
  render(<BulkBar count={count} {...props} />)
  return props
}

describe("BulkBar", () => {
  it("says how many are selected", () => {
    show(3)
    expect(screen.getByText("3 selected")).toBeInTheDocument()
  })

  it("renders nothing with no selection", () => {
    const { container } = render(<BulkBar count={0} onComplete={vi.fn()} onMove={vi.fn()} onDelete={vi.fn()} onClear={vi.fn()} />)
    expect(container).toBeEmptyDOMElement()
  })

  it("Complete, Delete and × call back", () => {
    const p = show()
    fireEvent.click(screen.getByRole("button", { name: "Complete" }))
    fireEvent.click(screen.getByRole("button", { name: "Delete" }))
    fireEvent.click(screen.getByRole("button", { name: "Clear selection" }))
    expect(p.onComplete).toHaveBeenCalled()
    expect(p.onDelete).toHaveBeenCalled()
    expect(p.onClear).toHaveBeenCalled()
  })

  it("Move to lists the stages", async () => {
    const p = show()
    fireEvent.click(screen.getByRole("button", { name: "Move to" }))
    expect((await screen.findAllByRole("menuitem")).map((i) => i.textContent)).toEqual(["Intake", "Triage", "Approved", "Build", "Verify", "Evidence", "Ship", "Done"])
    fireEvent.click(screen.getByRole("menuitem", { name: "Build" }))
    expect(p.onMove).toHaveBeenCalledWith("build")
  })
})
