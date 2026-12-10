import { SidebarProvider } from "@hardness/ui/components/sidebar"
import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { fireEvent, render, screen, waitFor, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { boardKeys } from "../../../hooks/use-board"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Board } from "../../../types"
import "./test-utils"

let search = "view=agents"
const replace = vi.fn()
const push = vi.fn()
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace, push }),
  usePathname: () => "/dashboard/board",
}))

const deleteView = vi.fn()
const createTask = vi.fn()
vi.mock("../../../hooks/use-board", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../../hooks/use-board")>()),
  useDeleteView: () => ({ mutate: deleteView }),
  useCreateTask: () => ({ mutate: createTask }),
}))

const toast = vi.fn()
vi.mock("@hardness/ui/components/sonner", () => ({
  toast: Object.assign((...a: unknown[]) => toast(...a), { error: (...a: unknown[]) => toast(...a) }),
}))

import { BoardSidebarSections } from "../../board-sidebar-sections"

const withSaved: Board = {
  ...MOCK_BOARD,
  views: [...MOCK_BOARD.views, { id: "view-1", name: "Hooks work", icon: "saved", query: "label=hooks" }],
}

function show(board: Board = withSaved) {
  const client = new QueryClient()
  client.setQueryData(boardKeys.board, board)
  render(
    <QueryClientProvider client={client}>
      <SidebarProvider>
        <BoardSidebarSections />
      </SidebarProvider>
    </QueryClientProvider>,
  )
}

const row = (name: RegExp | string) => screen.getByRole("link", { name }).closest("li") as HTMLElement

beforeEach(() => {
  search = "view=agents"
  vi.clearAllMocks()
})

describe("BoardSidebarSections", () => {
  it("lists the views with their counts, linking to ?view and marking the current one", () => {
    show()
    const open = MOCK_BOARD.tasks.filter((t) => t.stage !== "done")
    const link = screen.getByRole("link", { name: /Agents working/ })
    expect(link).toHaveAttribute("href", "/dashboard/board?view=agents")
    expect(link).toHaveAttribute("aria-current", "page")
    expect(row(/Agents working/)).toHaveTextContent(String(open.filter((t) => t.state === "working").length))
    expect(row(/Everything/)).toHaveTextContent(String(open.length))
    expect(row(/Due soon/)).toHaveTextContent(String(open.filter((t) => t.dueSoon).length))
    expect(screen.getByRole("link", { name: /Everything/ })).not.toHaveAttribute("aria-current")
    expect(screen.queryByRole("link", { name: /Waiting on you/ })).not.toBeInTheDocument()
  })

  it("hides a count at 0", () => {
    show({ ...withSaved, tasks: withSaved.tasks.map((t) => ({ ...t, dueSoon: false })) })
    expect(row(/Due soon/)).not.toHaveTextContent(/\d/)
  })

  it("lists saved views after the built-in ones", () => {
    show()
    const names = screen.getAllByRole("link").map((l) => l.textContent)
    expect(names.findIndex((n) => n?.includes("Hooks work"))).toBe(names.findIndex((n) => n?.includes("Due soon")) + 1)
    expect(screen.getByRole("link", { name: /Hooks work/ })).toHaveAttribute("href", "/dashboard/board?view=view-1")
  })

  it("deletes a saved view from its right-click menu", async () => {
    show()
    fireEvent.contextMenu(screen.getByRole("link", { name: /Hooks work/ }))
    // A plain click, as the card menu's tests do: userEvent's pointer sequence runs through the menu's own press
    // tracking, which can swallow the click when the run is under load.
    fireEvent.click(await screen.findByRole("menuitem", { name: "Delete view" }))
    expect(deleteView).toHaveBeenCalledWith("view-1")
  })

  it("gives a built-in view no menu", () => {
    show()
    fireEvent.contextMenu(screen.getByRole("link", { name: /Everything/ }))
    expect(screen.queryByRole("menuitem", { name: "Delete view" })).not.toBeInTheDocument()
  })

  it("lists projects with their status, a play icon with a folder, and toggles ?project", () => {
    show()
    const link = screen.getByRole("link", { name: /luna-notch/ })
    expect(link).toHaveAttribute("href", "/dashboard/board?view=agents&project=luna-notch")
    expect(link).toHaveTextContent("10 open · 2 running · 2 waiting")
    expect(within(link).getByTestId("has-folder")).toBeInTheDocument()
    expect(within(screen.getByRole("link", { name: /site/ })).queryByTestId("has-folder")).not.toBeInTheDocument()
  })

  it("a second click on the chosen project clears it", () => {
    search = "view=agents&project=luna-notch"
    show()
    const link = screen.getByRole("link", { name: /luna-notch/ })
    expect(link).toHaveAttribute("aria-current", "true")
    expect(link).toHaveAttribute("href", "/dashboard/board?view=agents")
  })

  it("a project's right-click menu says what comes later", async () => {
    show()
    fireEvent.contextMenu(screen.getByRole("link", { name: /pandacode/ }))
    await userEvent.click(await screen.findByRole("menuitem", { name: "Project settings…" }))
    expect(toast).toHaveBeenCalledWith(expect.stringMatching(/comes later/i))
    toast.mockClear()
    fireEvent.contextMenu(screen.getByRole("link", { name: /pandacode/ }))
    expect(await screen.findByRole("menuitem", { name: "Show in Finder" })).toBeInTheDocument()
    expect(screen.getByRole("menuitem", { name: "Archive" })).toBeInTheDocument()
  })

  it("lists templates with their estimate; a click makes the task in Intake and opens it", async () => {
    show()
    const button = screen.getByRole("button", { name: /Weekly release notes/ })
    expect(button.closest("li")).toHaveTextContent("30m")
    await userEvent.click(button)
    expect(createTask).toHaveBeenCalledTimes(1)
    const [input, opts] = createTask.mock.calls[0]
    expect(input).toMatchObject({ title: "Weekly release notes", estimate: "30m" })
    expect(input.triage).toBeFalsy()
    opts.onSuccess({ id: "LUNA-60" })
    expect(replace).toHaveBeenCalledWith("/dashboard/board?view=agents&task=LUNA-60", { scroll: false })
  })

  it("says how to make a template when there are none", () => {
    show({ ...withSaved, templates: [] })
    expect(
      screen.getByText((_, el) => el?.tagName === "P" && el.textContent === "Save a task as a template: the  in its inspector, or right-click a card."),
    ).toBeInTheDocument()
  })

  it("ends with the Inbox note and New project, which sets ?new=project", () => {
    show()
    expect(screen.getByText("“Waiting on you” moved: it is the Inbox now.")).toBeInTheDocument()
    fireEvent.click(screen.getByRole("button", { name: /New project/ }))
    expect(replace).toHaveBeenCalledWith("/dashboard/board?view=agents&new=project", { scroll: false })
  })

  describe("Find a task", () => {
    it("shows a / keycap and writes ?q as you type", async () => {
      show()
      const box = screen.getByRole("searchbox", { name: "Find a task" })
      expect(screen.getByText("/")).toBeInTheDocument()
      await userEvent.type(box, "hook")
      expect(replace).toHaveBeenLastCalledWith("/dashboard/board?view=agents&q=hook", { scroll: false })
    })

    it("starts from ?q and drops it when emptied", async () => {
      search = "q=hook"
      show()
      const box = screen.getByRole("searchbox", { name: "Find a task" })
      expect(box).toHaveValue("hook")
      await userEvent.clear(box)
      expect(replace).toHaveBeenLastCalledWith("/dashboard/board", { scroll: false })
    })

    it("/ focuses it unless focus is in a field", async () => {
      show()
      const box = screen.getByRole("searchbox", { name: "Find a task" })
      await userEvent.keyboard("/")
      await waitFor(() => expect(box).toHaveFocus())
      expect(box).toHaveValue("")
      box.blur()
      const other = document.createElement("input")
      document.body.append(other)
      other.focus()
      await userEvent.keyboard("/")
      expect(other).toHaveFocus()
      other.remove()
    })
  })
})
