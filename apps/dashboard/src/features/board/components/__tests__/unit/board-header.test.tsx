import { TooltipProvider } from "@hardness/ui/components/tooltip"
import { render, screen, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { applyBoardFilters } from "../../../lib/filters"
import { boardSummary } from "../../../lib/stages"
import { MOCK_BOARD } from "../../../services/mock-data"
import "./test-utils"

let search = ""
const replace = vi.fn()
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace }),
  usePathname: () => "/dashboard/board",
}))

import { BoardHeader } from "../../board-header"

const show = (onNewTask = vi.fn()) => {
  const tasks = applyBoardFilters(MOCK_BOARD, new URLSearchParams(search))
  render(
    <TooltipProvider>
      <BoardHeader board={MOCK_BOARD} tasks={tasks} onNewTask={onNewTask} />
    </TooltipProvider>,
  )
  return onNewTask
}

beforeEach(() => {
  search = ""
  replace.mockClear()
})

describe("BoardHeader title and summary", () => {
  it("names Everything and summarises the open tasks", () => {
    show()
    expect(screen.getByRole("heading", { name: "Everything" })).toBeInTheDocument()
    expect(screen.getByText(boardSummary(MOCK_BOARD.tasks))).toBeInTheDocument()
    expect(screen.getByText(/open · \d+ waiting on you · \d+ agents? working/)).toBeInTheDocument()
  })

  it("uses a view's name", () => {
    search = "view=agents"
    show()
    expect(screen.getByRole("heading", { name: "Agents working" })).toBeInTheDocument()
  })

  it("uses the project's name when one project is picked", () => {
    search = "project=pandacode"
    show()
    expect(screen.getByRole("heading", { name: "pandacode" })).toBeInTheDocument()
  })

  it("counts matches while anything filters", () => {
    search = "project=pandacode"
    show()
    const open = MOCK_BOARD.tasks.filter((t) => t.stage !== "done").length
    expect(screen.getByText(`2 of ${open} open match`)).toBeInTheDocument()
  })

  it("a text search filters too", () => {
    search = "q=hook"
    show()
    expect(screen.getByText(/of \d+ open match$/)).toBeInTheDocument()
  })
})

describe("BoardHeader segments", () => {
  it("has Board selected, Today and Inbox disabled", () => {
    show()
    expect(screen.getByRole("radio", { name: "Board" })).toBeChecked()
    expect(screen.getByRole("radio", { name: "Today" })).toBeDisabled()
    expect(screen.getByRole("radio", { name: /Inbox/ })).toBeDisabled()
  })

  it("the Inbox badge counts the tasks waiting on you", () => {
    show()
    const waiting = MOCK_BOARD.tasks.filter((t) => t.state === "waiting" || t.state === "approval").length
    expect(waiting).toBeGreaterThan(0)
    expect(within(screen.getByRole("radio", { name: /Inbox/ }).closest("label,button,span") as HTMLElement).getAllByText(String(waiting)).length).toBeGreaterThan(0)
  })

  it("says Coming later on a disabled segment", async () => {
    show()
    await userEvent.hover(screen.getByText("Today"))
    expect((await screen.findAllByText("Coming later")).length).toBeGreaterThan(0)
  })
})

describe("BoardHeader tools", () => {
  it("Filter shows no badge without filters, the active-category count with them", () => {
    show()
    expect(screen.getByRole("button", { name: "Filter" })).toBeInTheDocument()
  })

  it("the badge counts categories, not values", () => {
    search = "project=pandacode,site&type=bug"
    show()
    expect(screen.getByRole("button", { name: "Filter, 2 active" })).toBeInTheDocument()
  })

  it("Filter opens the menu", async () => {
    show()
    await userEvent.click(screen.getByRole("button", { name: "Filter" }))
    expect(screen.getByRole("textbox", { name: "Filter by…" })).toBeInTheDocument()
  })

  it("Display opens the menu", async () => {
    show()
    await userEvent.click(screen.getByRole("button", { name: "Display" }))
    expect(screen.getByRole("radio", { name: "List" })).toBeInTheDocument()
    expect(screen.queryByText("Show Done expanded")).not.toBeInTheDocument()
  })

  it("New task calls onNewTask and has ⌘N in its tooltip", async () => {
    const onNewTask = show()
    const button = screen.getByRole("button", { name: /New task/ })
    await userEvent.click(button)
    expect(onNewTask).toHaveBeenCalled()
    await userEvent.hover(button)
    expect(await screen.findByText("⌘N")).toBeInTheDocument()
  })
})
