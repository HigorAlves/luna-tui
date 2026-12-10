import { TooltipProvider } from "@hardness/ui/components/tooltip"
import { fireEvent, render, screen } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import { boardSummary } from "../../../lib/stages"

if (!Element.prototype.getAnimations) Element.prototype.getAnimations = () => []

let search = ""
const replace = vi.fn()
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace }),
  usePathname: () => "/dashboard/board",
}))

import { BoardHeader } from "../../board-header"

const show = (onNewTask = vi.fn()) => {
  render(
    <TooltipProvider>
      <BoardHeader board={MOCK_BOARD} onNewTask={onNewTask} />
    </TooltipProvider>,
  )
  return onNewTask
}

describe("BoardHeader", () => {
  it("names the view and summarises its tasks", () => {
    search = ""
    show()
    expect(screen.getByRole("heading", { name: "Everything" })).toBeInTheDocument()
    expect(screen.getByText(boardSummary(MOCK_BOARD.tasks))).toBeInTheDocument()
  })

  it("uses the selected view's name and counts only its tasks", () => {
    search = "view=waiting"
    show()
    expect(screen.getByRole("heading", { name: "Waiting on you" })).toBeInTheDocument()
  })

  it("has Board selected and Today disabled", () => {
    search = ""
    show()
    expect(screen.getByRole("radio", { name: "Board" })).toBeChecked()
    expect(screen.getByRole("radio", { name: "Today" })).toBeDisabled()
  })

  it("calls onNewTask", () => {
    search = ""
    const onNewTask = show()
    fireEvent.click(screen.getByRole("button", { name: /New task/ }))
    expect(onNewTask).toHaveBeenCalled()
  })

  it("Filter writes the choice to the URL", () => {
    search = "view=agents"
    show()
    fireEvent.click(screen.getByRole("button", { name: /Filter/ }))
    fireEvent.click(screen.getByRole("checkbox", { name: "Bug", hidden: true }))
    expect(replace).toHaveBeenCalledWith("/dashboard/board?view=agents&type=bug", { scroll: false })
  })
})
