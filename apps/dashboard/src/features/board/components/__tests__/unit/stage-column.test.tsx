import { KanbanProvider } from "@hardness/ui/components/kanban"
import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { fireEvent, render, screen } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import { DEFAULT_DISPLAY } from "../../../lib/display"
import { STAGE_BY_ID } from "../../../lib/stages"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { StageId, Task } from "../../../types"
import { StageColumn, type ColumnHint } from "../../stage-column"
import { spyActions } from "./card-test-helpers"
import "./test-utils"

vi.mock("@/shared/hooks/use-reduced-motion", () => ({ useReducedMotion: () => false }))

const sample = MOCK_BOARD.tasks[0] as Task

function show(id: StageId, count: number, extra: Partial<Parameters<typeof StageColumn>[0]> = {}) {
  const tasks = Array.from({ length: count }, (_, i) => ({ ...sample, id: `T-${i}`, stage: id, state: "idle" as const, runs: [], agent: undefined, pr: undefined }))
  const actions = spyActions()
  const onPressCard = vi.fn()
  const stage = STAGE_BY_ID[id]
  render(
    <QueryClientProvider client={new QueryClient()}>
      <KanbanProvider value={tasks.map((t) => ({ id: t.id, name: t.title, column: id }))} columns={[{ id, name: stage.name }]}>
        <StageColumn
          id={id}
          title={stage.name}
          stage={stage}
          tasks={tasks}
          projects={MOCK_BOARD.projects}
          display={DEFAULT_DISPLAY}
          actions={actions}
          onPressCard={onPressCard}
          {...extra}
        />
      </KanbanProvider>
    </QueryClientProvider>,
  )
  return { actions, onPressCard, tasks }
}

describe("StageColumn header", () => {
  it("n / limit stays neutral at the limit", () => {
    show("build", 3)
    expect(screen.getByText("3 / 3")).not.toHaveClass("text-state-approval-text")
  })

  it("turns amber past the limit, with the notch's help text", () => {
    show("build", 4)
    const count = screen.getByText("4 / 3")
    expect(count).toHaveClass("text-state-approval-text")
    expect(count).toHaveAttribute("title", "Limit 3: past it the count turns amber, nothing is refused")
  })

  it("a plain count where there is no limit", () => {
    show("verify", 2)
    expect(screen.getByText("2")).toBeInTheDocument()
  })

  it("Approved has a lock that says why", () => {
    show("approved", 1)
    expect(screen.getByRole("img", { name: "Only Approve moves a card here" })).toBeInTheDocument()
  })

  it("says when the filtered project skips the stage", () => {
    show("triage", 1, { skippedFor: "site" })
    expect(screen.getByText("Skipped for site")).toBeInTheDocument()
  })

  it("while a card is held over it, the header is the hint, in the accent", () => {
    const hint: ColumnHint = { text: "Triage → Approved · approves it", ok: true }
    show("approved", 1, { hint })
    expect(screen.getByText(hint.text)).toHaveClass("text-primary")
    expect(screen.queryByText("Approved")).not.toBeInTheDocument()
  })

  it("Done's header folds it to a rail", () => {
    const onFold = vi.fn()
    show("done", 1, { onFold })
    fireEvent.click(screen.getByRole("button", { name: "Fold Done to a rail" }))
    expect(onFold).toHaveBeenCalled()
  })
})

describe("StageColumn body", () => {
  it("Intake offers Add to Intake, and the field opens from it", () => {
    const onOpenChange = vi.fn()
    show("intake", 2, { quickAdd: { defaultProjectId: null, open: false, onOpenChange, onOpenSheet: vi.fn() } })
    fireEvent.click(screen.getByRole("button", { name: /Add to Intake/ }))
    expect(onOpenChange).toHaveBeenCalledWith(true)
  })

  it("no quick add outside Intake or when read-only", () => {
    show("build", 1, { quickAdd: { defaultProjectId: null, open: false, onOpenChange: vi.fn(), onOpenSheet: vi.fn() } })
    expect(screen.queryByRole("button", { name: /Add to Intake/ })).not.toBeInTheDocument()
  })

  it("no quick add when read-only", () => {
    show("intake", 1, { readOnly: true, quickAdd: { defaultProjectId: null, open: false, onOpenChange: vi.fn(), onOpenSheet: vi.fn() } })
    expect(screen.queryByRole("button", { name: /Add to Intake/ })).not.toBeInTheDocument()
  })

  it("a click on a card reports the card and the click", () => {
    const { onPressCard, tasks } = show("verify", 2)
    fireEvent.click(document.querySelector('[data-kanban-card="T-1"]') as HTMLElement, { metaKey: true })
    expect(onPressCard).toHaveBeenCalledTimes(1)
    expect(onPressCard.mock.calls[0][0]).toBe(tasks[1])
    expect(onPressCard.mock.calls[0][1].metaKey).toBe(true)
  })

  it("marks the open, selected and focused cards", () => {
    show("verify", 3, { openTaskId: "T-0", selected: new Set(["T-1"]), focusedId: "T-2" })
    expect(document.querySelector('[data-kanban-card="T-1"]')).toHaveAttribute("data-selected")
    expect(document.querySelector('[data-kanban-card="T-0"]')).toHaveAttribute("data-open")
    expect(document.querySelector('[data-kanban-card="T-2"]')?.className).toContain("outline-primary")
  })
})
