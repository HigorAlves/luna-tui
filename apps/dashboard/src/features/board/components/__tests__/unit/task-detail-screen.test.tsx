import { render, screen, waitFor, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import { TaskDetailScreen } from "../../task-detail-screen"
import { seededClient, withClient } from "./board-fixtures"

const push = vi.fn()
vi.mock("next/navigation", () => ({ usePathname: () => "/dashboard/board/tasks/LUNA-45", useRouter: () => ({ push }) }))

const setDone = vi.fn()
const deleteTasks = vi.fn()
const restore = vi.fn()
vi.mock("../../../hooks/use-board", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../../hooks/use-board")>()),
  useSetDone: () => ({ mutate: setDone }),
  useDeleteTasks: () => ({ mutate: deleteTasks }),
  useRestoreTasks: () => ({ mutate: restore }),
}))
const toast = vi.fn()
vi.mock("@hardness/ui/components/sonner", () => ({ toast: Object.assign((...a: unknown[]) => toast(...a), { error: (...a: unknown[]) => toast(...a) }) }))

const open = MOCK_BOARD.tasks.filter((t) => t.stage !== "done")
const page = (id = "LUNA-45", client = seededClient()) => render(<TaskDetailScreen taskId={id} />, { wrapper: withClient(client) })
const heading = (name: string | RegExp = "Hook state hardening") => screen.findByRole("heading", { level: 1, name })
beforeEach(() => vi.clearAllMocks())

describe("TaskDetailScreen", () => {
  it("shows the band: back, breadcrumb with the project, position", async () => {
    page()
    await heading()
    const idx = open.findIndex((t) => t.id === "LUNA-45")
    expect(screen.getByText(`${idx + 1} of ${open.length}`)).toBeInTheDocument()
    expect(screen.getByRole("link", { name: "Back to the board" })).toHaveAttribute("href", "/dashboard/board")
    const crumbs = screen.getByRole("navigation", { name: "Breadcrumb" })
    expect(within(crumbs).getByRole("link", { name: "Board" })).toHaveAttribute("href", "/dashboard/board")
    expect(within(crumbs).getByText("luna-notch")).toBeInTheDocument()
    expect(within(crumbs).getByText("LUNA-45")).toBeInTheDocument()
  })

  it("mirrors the notch: chips, run strip, description, acceptance, subtasks, tabs and composer", async () => {
    page()
    await heading()
    const chips = screen.getByRole("list", { name: "Task details" })
    for (const name of ["Stage: Build", "Priority: Urgent", "Project: luna-notch"]) expect(within(chips).getByRole("button", { name })).toBeInTheDocument()
    expect(within(chips).getByText("Bug")).toBeInTheDocument()
    expect(within(chips).getByText("3h")).toBeInTheDocument()
    expect(within(chips).getByText("Due today")).toBeInTheDocument()
    expect(within(chips).getByText("hooks")).toBeInTheDocument()
    expect(screen.getByText(/Claude Code is working/)).toBeInTheDocument()
    expect(screen.getByRole("heading", { name: "Description" })).toBeInTheDocument()
    expect(screen.getByRole("heading", { name: "Acceptance criteria" })).toBeInTheDocument()
    expect(screen.getByRole("heading", { name: "Subtasks" })).toBeInTheDocument()
    expect(screen.getByTestId("subtasks-meter")).toBeInTheDocument()
    expect(screen.getAllByRole("tab").map((t) => t.textContent?.trim())).toEqual(["Activity", "Comments 2", "Runs 2", "Changes 3"])
    expect(screen.getByRole("textbox", { name: "Comment" })).toBeInTheDocument()
  })

  it("has no stage strip, no Timeline tab and no Jira row", async () => {
    page()
    await heading()
    expect(screen.queryByRole("tab", { name: /Timeline/ })).not.toBeInTheDocument()
    expect(screen.queryByText("PLAT-412")).not.toBeInTheDocument()
    expect(screen.queryByText("Jira")).not.toBeInTheDocument()
    expect(screen.queryByRole("heading", { name: "Timeline" })).not.toBeInTheDocument()
    expect(screen.queryByText(/waiting for Start/)).not.toBeInTheDocument()
  })

  it("the right rail has Properties, Agent, Links and Clocks, and when it was created", async () => {
    page()
    await heading()
    const rail = screen.getByRole("complementary", { name: "Properties" })
    for (const g of ["Properties", "Agent", "Links", "Clocks"]) expect(within(rail).getByRole("region", { name: g })).toBeInTheDocument()
    const props = within(within(rail).getByRole("region", { name: "Properties" }))
    for (const k of ["Stage", "Priority", "Project", "Type", "Labels", "Estimate", "Due", "Planned"]) expect(props.getByText(k)).toBeInTheDocument()
    expect(props.getByText("Today 10:00 – 11:30")).toBeInTheDocument()
    const agent = within(within(rail).getByRole("region", { name: "Agent" }))
    for (const k of ["Harness", "Engine", "Runs on", "Spent"]) expect(agent.getByText(k)).toBeInTheDocument()
    expect(within(rail).getByText("bug/PLAT-412")).toBeInTheDocument()
    expect(within(rail).getByText("In Build")).toBeInTheDocument()
    expect(within(rail).getByText("Created → done")).toBeInTheDocument()
    expect(within(rail).getByText("Created Tue 09:12 · updated 10:24")).toBeInTheDocument()
  })

  it("Links says the PR opens at the end of Build, only in Build and Approved", async () => {
    const first = page()
    await heading()
    expect(screen.getByText("Opens at the end of Build")).toBeInTheDocument()
    first.unmount()
    page("LUNA-40")
    await heading(/Claude control protocol/)
    expect(screen.queryByText("Opens at the end of Build")).not.toBeInTheDocument()
    expect(screen.getByText("#27 · Ready to merge")).toBeInTheDocument()
  })

  it("links previous and next through the open tasks in board order", async () => {
    page()
    await heading()
    const idx = open.findIndex((t) => t.id === "LUNA-45")
    expect(screen.getByRole("link", { name: "Previous task" })).toHaveAttribute("href", `/dashboard/board/tasks/${open[idx - 1]!.id}`)
    expect(screen.getByRole("link", { name: "Next task" })).toHaveAttribute("href", `/dashboard/board/tasks/${open[idx + 1]!.id}`)
  })

  it("has no previous link on the first task", async () => {
    page(open[0]!.id)
    await heading(open[0]!.title)
    expect(screen.queryByRole("link", { name: "Previous task" })).not.toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Previous task" })).toBeDisabled()
  })

  it("copies the link", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true })
    page()
    await heading()
    await userEvent.click(screen.getByRole("button", { name: "Copy link" }))
    expect(writeText).toHaveBeenCalled()
    await waitFor(() => expect(toast).toHaveBeenCalledWith("Link copied"))
  })

  describe("the ⋯ menu", () => {
    const more = async () => {
      await userEvent.click(await screen.findByRole("button", { name: "More" }))
    }

    it("Mark done ticks it done", async () => {
      page()
      await heading()
      await more()
      await userEvent.click(await screen.findByRole("menuitem", { name: "Mark done" }))
      expect(setDone).toHaveBeenCalledWith({ id: "LUNA-45", done: true }, expect.anything())
    })

    it("a done task offers Mark as not done", async () => {
      page("LUNA-28")
      await heading(/Sparkle appcast/)
      await more()
      await userEvent.click(await screen.findByRole("menuitem", { name: "Mark as not done" }))
      expect(setDone).toHaveBeenCalledWith({ id: "LUNA-28", done: false }, expect.anything())
    })

    it("Open pull request # only with a PR", async () => {
      const first = page()
      await heading()
      await more()
      expect(screen.queryByRole("menuitem", { name: /Open pull request/ })).not.toBeInTheDocument()
      first.unmount()
      page("LUNA-40")
      await heading(/Claude control protocol/)
      await more()
      expect(await screen.findByRole("menuitem", { name: "Open pull request #27" })).toBeInTheDocument()
    })

    it("Save as template says it comes later", async () => {
      page()
      await heading()
      await more()
      await userEvent.click(await screen.findByRole("menuitem", { name: "Save as template" }))
      expect(toast).toHaveBeenCalledWith(expect.stringMatching(/comes later/))
    })

    it("Delete removes it, goes back to the board and offers Undo", async () => {
      page()
      await heading()
      await more()
      await userEvent.click(await screen.findByRole("menuitem", { name: "Delete" }))
      expect(deleteTasks).toHaveBeenCalledWith(["LUNA-45"], expect.anything())
      expect(push).toHaveBeenCalledWith("/dashboard/board")
      const removed = [{ task: { id: "LUNA-45" }, index: 7 }]
      deleteTasks.mock.calls[0][1].onSuccess(removed)
      const [message, options] = toast.mock.calls.at(-1)!
      expect(message).toBe("Deleted LUNA-45")
      options.action.onClick()
      expect(restore).toHaveBeenCalledWith(removed)
    })
  })

  it("Esc goes back to the board", async () => {
    page()
    await heading()
    await userEvent.keyboard("{Escape}")
    expect(push).toHaveBeenCalledWith("/dashboard/board")
  })

  it("Esc inside a field does not leave the page", async () => {
    page()
    await heading()
    await userEvent.type(screen.getByRole("textbox", { name: "Comment" }), "hi{Escape}")
    expect(push).not.toHaveBeenCalled()
  })

  it("posts a comment locally", async () => {
    page()
    await heading()
    await userEvent.type(screen.getByRole("textbox", { name: "Comment" }), "Looks good{Enter}")
    expect(await screen.findByText("Looks good")).toBeInTheDocument()
  })

  it("the run strip carries Open session and Stop", async () => {
    page()
    await heading()
    expect(screen.getByRole("button", { name: "Open session" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Stop" })).toBeInTheDocument()
  })

  it("stacks the rail under the content on narrow screens (and sits beside it from lg)", async () => {
    page()
    await heading()
    const rail = screen.getByRole("complementary", { name: "Properties" })
    expect(rail.parentElement).toHaveClass("flex-col", "lg:flex-row")
    expect(rail).toHaveClass("lg:w-80")
  })

  it("says so for an unknown task", async () => {
    const client = seededClient()
    client.setQueryData(["board", "task", "NOPE-1"], null)
    page("NOPE-1", client)
    expect(await screen.findByText("Task not found")).toBeInTheDocument()
  })
})
