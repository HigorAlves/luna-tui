import { KanbanProvider } from "@hardness/ui/components/kanban"
import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { fireEvent, render, screen, within } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import { StageColumn } from "../../stage-column"

let search = ""
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace: vi.fn() }),
  usePathname: () => "/dashboard/board",
}))

import { BoardColumns } from "../../board-columns"

const wrap = (ui: React.ReactNode) => (
  <QueryClientProvider client={new QueryClient()}>{ui}</QueryClientProvider>
)
const stage = (id: string) => MOCK_BOARD.stages.find((s) => s.id === id) as (typeof MOCK_BOARD.stages)[number]
const task = MOCK_BOARD.tasks[0]

function column(id: string, count: number) {
  const tasks = Array.from({ length: count }, (_, i) => ({ ...task, id: `T-${i}`, stage: stage(id).id }))
  render(
    <KanbanProvider value={tasks.map((t) => ({ id: t.id, name: t.title, column: id }))} columns={[{ id, name: stage(id).name }]}>
      <StageColumn stage={stage(id)} tasks={tasks} projects={MOCK_BOARD.projects} onOpenTask={vi.fn()} onMove={vi.fn()} onAdd={id === "intake" ? vi.fn() : undefined} />
    </KanbanProvider>,
  )
}

describe("StageColumn header", () => {
  it("shows n / limit and stays neutral at the limit", () => {
    column("build", 3)
    const label = screen.getByText("3 / 3")
    expect(label).not.toHaveClass("text-state-approval-text")
  })

  it("turns amber past the limit", () => {
    column("build", 4)
    expect(screen.getByText("4 / 3")).toHaveClass("text-state-approval-text")
  })

  it("shows a plain count where there is no limit, and Add to Intake on Intake", () => {
    column("intake", 2)
    expect(screen.getByText("2")).toBeInTheDocument()
    expect(screen.getByRole("button", { name: /Add to Intake/ })).toBeInTheDocument()
  })
})

describe("BoardColumns", () => {
  it("labels the groups and folds Done into a rail that unfolds", () => {
    search = ""
    render(wrap(<BoardColumns board={MOCK_BOARD} onOpenTask={vi.fn()} />))
    for (const g of ["Plan", "Make", "Ship"]) expect(screen.getByRole("heading", { name: g })).toBeInTheDocument()
    expect(screen.queryByRole("group", { name: "Done" })).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole("button", { name: /Done/ }))
    expect(screen.getByRole("group", { name: "Done" })).toBeInTheDocument()
  })

  it("applies the view from the URL", () => {
    search = "view=agents"
    render(wrap(<BoardColumns board={MOCK_BOARD} onOpenTask={vi.fn()} />))
    const working = MOCK_BOARD.tasks.filter((t) => t.state === "working").length
    expect(document.querySelectorAll("[data-kanban-card]").length).toBe(working)
    expect(within(screen.getByRole("group", { name: "Build" })).getAllByText(/LUNA|PAN/).length).toBeGreaterThan(0)
  })
})
