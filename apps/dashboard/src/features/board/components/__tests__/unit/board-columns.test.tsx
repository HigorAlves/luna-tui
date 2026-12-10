import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import { DEFAULT_DISPLAY, type DisplaySettings } from "../../../lib/display"
import { boardService } from "../../../services/board-service"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Task } from "../../../types"
import "./test-utils"

let search = ""
const replace = vi.fn()
const push = vi.fn()
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace, push }),
  usePathname: () => "/dashboard/board",
}))

const toastFn = vi.hoisted(() => Object.assign(vi.fn(), { error: vi.fn(), success: vi.fn() }))
vi.mock("@hardness/ui/components/sonner", () => ({ toast: toastFn }))
vi.mock("@/shared/hooks/use-reduced-motion", () => ({ useReducedMotion: () => false }))

import { BoardColumns } from "../../board-columns"

const STORAGE = "luna.board.done-open"

function show(over: { tasks?: Task[]; display?: Partial<DisplaySettings>; openTaskId?: string | null; board?: typeof MOCK_BOARD } = {}) {
  const onOpenTask = vi.fn()
  const board = over.board ?? MOCK_BOARD
  const view = render(
    <QueryClientProvider client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}>
      <BoardColumns
        board={board}
        tasks={over.tasks ?? board.tasks}
        display={{ ...DEFAULT_DISPLAY, ...over.display }}
        openTaskId={over.openTaskId ?? null}
        onOpenTask={onOpenTask}
      />
    </QueryClientProvider>,
  )
  return { onOpenTask, ...view }
}

const cardEl = (id: string) => document.querySelector(`[data-kanban-card="${id}"]`) as HTMLElement
const column = (name: string) => screen.getByRole("group", { name })

/** A pointer drag of one card to a column: the kanban finds the column with elementsFromPoint. */
function dragTo(cardId: string, columnName: string) {
  const target = column(columnName)
  document.elementsFromPoint = () => [target]
  const card = cardEl(cardId)
  fireEvent.pointerDown(card, { button: 0, clientX: 5, clientY: 5, pointerId: 1 })
  fireEvent.pointerMove(card, { clientX: 60, clientY: 60, pointerId: 1 })
  fireEvent.pointerMove(card, { clientX: 61, clientY: 61, pointerId: 1 })
  return {
    hint: () => within(target).queryByText(/→/),
    drop: () => fireEvent.pointerUp(card, { clientX: 61, clientY: 61, pointerId: 1 }),
  }
}

beforeEach(() => {
  search = ""
  window.localStorage.clear()
  HTMLElement.prototype.setPointerCapture = vi.fn()
  document.elementsFromPoint = () => []
})

afterEach(() => {
  vi.restoreAllMocks()
  vi.clearAllMocks()
})

describe("BoardColumns layout", () => {
  it("labels the groups Plan, Make and Ship, with the eight stages", () => {
    show()
    for (const g of ["Plan", "Make", "Ship"]) expect(screen.getByRole("heading", { name: g })).toBeInTheDocument()
    for (const s of ["Intake", "Triage", "Approved", "Build", "Verify", "Evidence", "Ship"]) expect(column(s)).toBeInTheDocument()
  })

  it("Done is folded by default: a rail with its count", () => {
    show()
    expect(screen.queryByRole("button", { name: "Fold Done to a rail" })).not.toBeInTheDocument()
    const done = MOCK_BOARD.tasks.filter((t) => t.stage === "done").length
    expect(screen.getByRole("button", { name: `Done, ${done}. Show` })).toBeInTheDocument()
  })

  it("unfolding Done is remembered, and folding it back too", () => {
    const { unmount } = show()
    fireEvent.click(screen.getByRole("button", { name: /^Done, \d+\. Show$/ }))
    expect(screen.getByRole("button", { name: "Fold Done to a rail" })).toBeInTheDocument()
    expect(window.localStorage.getItem(STORAGE)).toBe("1")
    unmount()
    show()
    fireEvent.click(screen.getByRole("button", { name: "Fold Done to a rail" }))
    expect(window.localStorage.getItem(STORAGE)).toBe("0")
    expect(screen.getByRole("button", { name: /^Done, \d+\. Show$/ })).toBeInTheDocument()
  })

  it("survives a blocked localStorage", () => {
    vi.spyOn(Storage.prototype, "getItem").mockImplementation(() => {
      throw new Error("blocked")
    })
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new Error("blocked")
    })
    show()
    fireEvent.click(screen.getByRole("button", { name: /^Done, \d+\. Show$/ }))
    expect(screen.getByRole("button", { name: "Fold Done to a rail" })).toBeInTheDocument()
  })

  it("another grouping is read-only: no group headers, no quick add", () => {
    show({ display: { groupBy: "project" } })
    expect(screen.queryByRole("heading", { name: "Plan" })).not.toBeInTheDocument()
    expect(screen.queryByRole("button", { name: /Add to Intake/ })).not.toBeInTheDocument()
    expect(screen.getByRole("group", { name: "luna-notch" })).toBeInTheDocument()
    expect(screen.getByRole("group", { name: "No project" })).toBeInTheDocument()
  })

  it("says the filtered project skips a stage", () => {
    search = "project=pandacode"
    show({ tasks: MOCK_BOARD.tasks.filter((t) => t.projectId === "pandacode") })
    expect(within(column("Triage")).getByText("Skipped for pandacode")).toBeInTheDocument()
    expect(within(column("Evidence")).getByText("Skipped for pandacode")).toBeInTheDocument()
    expect(within(column("Build")).queryByText(/Skipped for/)).not.toBeInTheDocument()
  })
})

describe("BoardColumns opening and selecting", () => {
  it("a click opens the card; clicking the open one reports it again for the screen to close", () => {
    const { onOpenTask } = show({ openTaskId: "LUNA-45" })
    fireEvent.click(cardEl("LUNA-45"))
    expect(onOpenTask).toHaveBeenCalledWith("LUNA-45")
  })

  it("⇧-click and ⌘-click select instead, and a bulk bar counts them", () => {
    const { onOpenTask } = show()
    fireEvent.click(cardEl("LUNA-45"), { shiftKey: true })
    fireEvent.click(cardEl("LUNA-48"), { metaKey: true })
    expect(onOpenTask).not.toHaveBeenCalled()
    expect(screen.getByText("2 selected")).toBeInTheDocument()
    fireEvent.click(cardEl("LUNA-48"), { metaKey: true })
    expect(screen.getByText("1 selected")).toBeInTheDocument()
    fireEvent.click(screen.getByRole("button", { name: "Clear selection" }))
    expect(screen.queryByText(/selected/)).not.toBeInTheDocument()
  })

  it("Complete marks the selection done", async () => {
    const setDone = vi.spyOn(boardService, "setDone")
    show()
    fireEvent.click(cardEl("LUNA-45"), { shiftKey: true })
    fireEvent.click(cardEl("LUNA-43"), { shiftKey: true })
    fireEvent.click(screen.getByRole("button", { name: "Complete" }))
    await waitFor(() => expect(setDone).toHaveBeenCalledTimes(2))
    expect(setDone).toHaveBeenCalledWith("LUNA-45", true)
  })

  it("bulk Move to goes through the gate: the refused stay, one toast says why", async () => {
    const moveTask = vi.spyOn(boardService, "moveTask")
    show()
    fireEvent.click(cardEl("LUNA-45"), { shiftKey: true }) // build
    fireEvent.click(cardEl("LUNA-51"), { shiftKey: true }) // intake
    fireEvent.click(screen.getByRole("button", { name: "Move to" }))
    fireEvent.click(await screen.findByRole("menuitem", { name: "Approved" }))
    expect(moveTask).not.toHaveBeenCalled()
    expect(toastFn.error).toHaveBeenCalled()
    fireEvent.click(screen.getByRole("button", { name: "Move to" }))
    fireEvent.click(await screen.findByRole("menuitem", { name: "Verify" }))
    await waitFor(() => expect(moveTask).toHaveBeenCalledWith("LUNA-45", "verify"))
  })
})

describe("BoardColumns delete and Undo", () => {
  it("deleting shows a 6 second toast whose Undo restores", async () => {
    const deleteTasks = vi.spyOn(boardService, "deleteTasks")
    const restoreTasks = vi.spyOn(boardService, "restoreTasks")
    show()
    fireEvent.click(cardEl("LUNA-51"), { shiftKey: true })
    fireEvent.click(screen.getByRole("button", { name: "Delete" }))
    await waitFor(() => expect(toastFn).toHaveBeenCalled())
    expect(deleteTasks).toHaveBeenCalledWith(["LUNA-51"])
    const [message, options] = toastFn.mock.calls[0]
    expect(message).toBe("Deleted LUNA-51")
    expect(options.duration).toBe(6000)
    expect(options.action.label).toBe("Undo")
    options.action.onClick()
    await waitFor(() => expect(restoreTasks).toHaveBeenCalled())
  })

  it("several tasks read 'Deleted 3 tasks'", async () => {
    show()
    for (const id of ["LUNA-51", "LUNA-52", "PAN-8"]) fireEvent.click(cardEl(id), { shiftKey: true })
    fireEvent.click(screen.getByRole("button", { name: "Delete" }))
    await waitFor(() => expect(toastFn).toHaveBeenCalledWith("Deleted 3 tasks", expect.anything()))
  })
})

describe("BoardColumns drag and drop", () => {
  it("while held over a column, its header says what dropping does", () => {
    show()
    const drag = dragTo("LUNA-48", "Approved")
    expect(drag.hint()).toHaveTextContent("Triage → Approved · approves it")
  })

  it("dropping on Approved approves", async () => {
    const approve = vi.spyOn(boardService, "approve")
    const moveTask = vi.spyOn(boardService, "moveTask")
    show()
    dragTo("LUNA-48", "Approved").drop()
    await waitFor(() => expect(approve).toHaveBeenCalledWith("LUNA-48"))
    expect(moveTask).not.toHaveBeenCalled()
  })

  it("a refused drop doesn't move, and the hint said so", () => {
    const moveTask = vi.spyOn(boardService, "moveTask")
    const approve = vi.spyOn(boardService, "approve")
    show()
    const drag = dragTo("LUNA-51", "Approved")
    expect(drag.hint()).toHaveTextContent("Intake → Approved · only Approve")
    drag.drop()
    expect(moveTask).not.toHaveBeenCalled()
    expect(approve).not.toHaveBeenCalled()
    expect(toastFn.error).toHaveBeenCalledWith("Intake → Approved · only Approve")
  })

  it("Evidence → Ship is Looks right", async () => {
    const looksRight = vi.spyOn(boardService, "looksRight")
    show()
    dragTo("LUNA-42", "Ship").drop()
    await waitFor(() => expect(looksRight).toHaveBeenCalledWith("LUNA-42"))
  })

  it("a plain move calls the service", async () => {
    const moveTask = vi.spyOn(boardService, "moveTask")
    show()
    dragTo("LUNA-45", "Verify").drop()
    await waitFor(() => expect(moveTask).toHaveBeenCalledWith("LUNA-45", "verify"))
  })

  it("a drag does not open the card", () => {
    const { onOpenTask } = show()
    dragTo("LUNA-45", "Verify").drop()
    fireEvent.click(cardEl("LUNA-45"))
    expect(onOpenTask).not.toHaveBeenCalled()
  })

  it("dropping on the folded Done rail completes the card", async () => {
    const moveTask = vi.spyOn(boardService, "moveTask")
    show()
    dragTo("LUNA-41", "Done").drop()
    await waitFor(() => expect(moveTask).toHaveBeenCalledWith("LUNA-41", "done"))
  })

  it("out of Done a card lands in Intake", async () => {
    window.localStorage.setItem(STORAGE, "1")
    const moveTask = vi.spyOn(boardService, "moveTask")
    show()
    const doneId = MOCK_BOARD.tasks.find((t) => t.stage === "done")?.id as string
    await screen.findByRole("button", { name: "Fold Done to a rail" })
    const drag = dragTo(doneId, "Build")
    expect(drag.hint()).toHaveTextContent("Done → Intake · back")
    drag.drop()
    await waitFor(() => expect(moveTask).toHaveBeenCalledWith(doneId, "intake"))
  })

  it("nothing drops under another grouping", () => {
    const moveTask = vi.spyOn(boardService, "moveTask")
    show({ display: { groupBy: "project" } })
    dragTo("LUNA-45", "No project").drop()
    expect(moveTask).not.toHaveBeenCalled()
  })
})

describe("BoardColumns keyboard", () => {
  const key = (k: string, init: KeyboardEventInit = {}) => act(() => void fireEvent.keyDown(document.body, { key: k, ...init }))

  it("arrows focus the first card, then walk the columns", async () => {
    show()
    key("ArrowDown")
    await waitFor(() => expect(document.activeElement).toBe(cardEl("LUNA-51")))
    key("ArrowDown")
    await waitFor(() => expect(document.activeElement).toBe(cardEl("LUNA-52")))
    key("ArrowRight")
    await waitFor(() => expect(document.activeElement).toBe(cardEl("LUNA-49")))
  })

  it("space opens the focused card instead of lifting it, and ⌘↩ opens the full page", async () => {
    const { onOpenTask } = show()
    key("ArrowDown")
    await waitFor(() => expect(document.activeElement).toBe(cardEl("LUNA-51")))
    fireEvent.keyDown(cardEl("LUNA-51"), { key: " " })
    expect(onOpenTask).toHaveBeenCalledWith("LUNA-51")
    expect(cardEl("LUNA-51")).not.toHaveAttribute("aria-pressed")
    fireEvent.keyDown(cardEl("LUNA-51"), { key: "Enter", metaKey: true })
    expect(push).toHaveBeenCalledWith("/dashboard/board/tasks/LUNA-51")
  })

  it("esc clears a selection first, then closes the open card", () => {
    const { onOpenTask } = show({ openTaskId: "LUNA-45" })
    fireEvent.click(cardEl("LUNA-48"), { shiftKey: true })
    key("Escape")
    expect(screen.queryByText(/selected/)).not.toBeInTheDocument()
    expect(onOpenTask).not.toHaveBeenCalled()
    key("Escape")
    expect(onOpenTask).toHaveBeenCalledWith("LUNA-45")
  })

  it("1 to 4 and 0 set the priority of the focused card", async () => {
    const setPriority = vi.spyOn(boardService, "setPriority")
    show()
    fireEvent.click(cardEl("LUNA-45"), { shiftKey: true })
    key("2")
    await waitFor(() => expect(setPriority).toHaveBeenCalledWith("LUNA-45", "high"))
  })

  it("x toggles done, backspace deletes with Undo", async () => {
    const setDone = vi.spyOn(boardService, "setDone")
    show()
    fireEvent.focus(cardEl("LUNA-45"))
    key("x")
    await waitFor(() => expect(setDone).toHaveBeenCalledWith("LUNA-45", true))
    key("Backspace")
    await waitFor(() => expect(toastFn).toHaveBeenCalledWith("Deleted LUNA-45", expect.objectContaining({ duration: 6000 })))
  })

  it("⌘⇧→ moves the card right through the gate", async () => {
    const moveTask = vi.spyOn(boardService, "moveTask")
    show()
    fireEvent.focus(cardEl("LUNA-45"))
    key("ArrowRight", { metaKey: true, shiftKey: true })
    await waitFor(() => expect(moveTask).toHaveBeenCalledWith("LUNA-45", "verify"))
  })

  it("⌘⇧→ from Triage goes through Approve, and ⌘⇧→ from Intake is refused", async () => {
    const approve = vi.spyOn(boardService, "approve")
    const moveTask = vi.spyOn(boardService, "moveTask")
    show()
    fireEvent.focus(cardEl("LUNA-48"))
    key("ArrowRight", { metaKey: true, shiftKey: true })
    await waitFor(() => expect(approve).toHaveBeenCalledWith("LUNA-48"))
    fireEvent.focus(cardEl("LUNA-51"))
    key("ArrowRight", { metaKey: true, shiftKey: true })
    expect(moveTask).not.toHaveBeenCalled()
  })

  it("⌘4 moves to the fourth shown column", async () => {
    const moveTask = vi.spyOn(boardService, "moveTask")
    show()
    fireEvent.focus(cardEl("LUNA-43")) // verify
    key("4", { metaKey: true })
    await waitFor(() => expect(moveTask).toHaveBeenCalledWith("LUNA-43", "build"))
  })

  it("n opens the quick add field in Intake", () => {
    show()
    key("n")
    expect(screen.getByPlaceholderText("Task title")).toBeInTheDocument()
  })

  it("typing in a field is left alone", () => {
    show()
    key("n")
    const input = screen.getByPlaceholderText("Task title")
    fireEvent.keyDown(input, { key: "x" })
    expect(toastFn).not.toHaveBeenCalled()
  })
})

describe("BoardColumns no match", () => {
  it("says so and clears the filters", () => {
    search = "project=pandacode&type=bug&view=agents&task=LUNA-1"
    show({ tasks: [] })
    expect(screen.getByText("No task matches.")).toBeInTheDocument()
    fireEvent.click(screen.getByRole("button", { name: "Clear filters" }))
    expect(replace).toHaveBeenCalledWith("/dashboard/board?task=LUNA-1", { scroll: false })
  })

  it("an empty board with no filters just shows empty columns", () => {
    show({ tasks: [] })
    expect(screen.queryByText("No task matches.")).not.toBeInTheDocument()
    expect(column("Intake")).toBeInTheDocument()
  })

  it("a footer counts what the filters hide", () => {
    search = "project=pandacode"
    show({ tasks: MOCK_BOARD.tasks.filter((t) => t.projectId === "pandacode") })
    expect(screen.getByText(/hidden by filters/)).toBeInTheDocument()
  })
})
