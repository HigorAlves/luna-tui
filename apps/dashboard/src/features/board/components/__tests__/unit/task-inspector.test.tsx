import { QueryClient } from "@tanstack/react-query"
import { render, screen, waitFor, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { TaskInspector } from "../../task-inspector"
import type { Task } from "../../../types"
import { seededClient, withClient } from "./board-fixtures"

vi.mock("next/navigation", () => ({ usePathname: () => "/dashboard/board", useRouter: () => ({ push: vi.fn() }) }))

const answer = vi.fn()
const move = vi.fn()
const setPriority = vi.fn()
vi.mock("../../../hooks/use-board", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../../hooks/use-board")>()),
  useAnswerAgent: () => ({ mutate: answer, isPending: false }),
  useMoveTask: () => ({ mutate: move }),
  useSetPriority: () => ({ mutate: setPriority }),
}))
const toast = vi.fn()
vi.mock("@hardness/ui/components/sonner", () => ({ toast: Object.assign((...a: unknown[]) => toast(...a), { error: (...a: unknown[]) => toast(...a) }) }))

const title = (name: string | RegExp) => screen.findByRole("heading", { name })
beforeEach(() => vi.clearAllMocks())

describe("TaskInspector", () => {
  it("sits beside the board: no backdrop over it", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    expect(document.querySelector("[data-slot=sheet-overlay], .fixed.inset-0.bg-black\\/10")).toBeNull()
  })

  it("renders nothing visible without a task id", () => {
    render(<TaskInspector taskId={null} onClose={() => {}} />, { wrapper: withClient() })
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument()
  })

  it("shows the header: id, project, Open full page, Save as template and close", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    expect(screen.getByText("LUNA-45")).toBeInTheDocument()
    expect(screen.getAllByText("luna-notch").length).toBeGreaterThan(0)
    expect(screen.getByRole("link", { name: /Open full page/ })).toHaveAttribute("href", "/dashboard/board/tasks/LUNA-45")
    expect(screen.getByRole("button", { name: "Save as template" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Close the card (esc)" })).toBeInTheDocument()
  })

  it("shows the chips: Stage, Priority, Due, Runs on and Estimate", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    const chips = screen.getByRole("list", { name: "Task details" })
    expect(within(chips).getByRole("button", { name: "Stage: Build" })).toBeInTheDocument()
    expect(within(chips).getByRole("button", { name: "Priority: Urgent" })).toBeInTheDocument()
    expect(within(chips).getByText("Due today")).toBeInTheDocument()
    expect(within(chips).getByText("Runs on Opus 5.5")).toBeInTheDocument()
    expect(within(chips).getByText("3h")).toBeInTheDocument()
  })

  it("moves a card from the Stage chip, through the gate", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    await userEvent.click(within(screen.getByRole("list", { name: "Task details" })).getByRole("button", { name: "Stage: Build" }))
    // Approved takes a card only through Approve.
    expect(await screen.findByRole("menuitem", { name: "Approved" })).toHaveAttribute("aria-disabled", "true")
    await userEvent.click(screen.getByRole("menuitem", { name: "Verify" }))
    expect(move).toHaveBeenCalledWith({ id: "LUNA-45", stage: "verify" }, expect.anything())
  })

  it("sets the priority from the Priority chip", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    await userEvent.click(within(screen.getByRole("list", { name: "Task details" })).getByRole("button", { name: "Priority: Urgent" }))
    await userEvent.click(await screen.findByRole("menuitem", { name: /^Low/ }))
    expect(setPriority).toHaveBeenCalledWith({ id: "LUNA-45", priority: "low" }, expect.anything())
  })

  it("shows the run strip", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    expect(screen.getByText(/phase 3 of 5, implement/)).toBeInTheDocument()
    expect(screen.getByText(/\$1\.42 of \$5/)).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Open session" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Stop" })).toBeInTheDocument()
  })

  it("has Details, Activity, Runs and Changes, with counts, and no Timeline", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    expect(screen.getAllByRole("tab").map((t) => t.textContent?.trim())).toEqual(["Details", "Activity 5", "Runs 2", "Changes 3"])
    expect(screen.queryByRole("tab", { name: /Timeline/ })).not.toBeInTheDocument()
    expect(screen.getByRole("tab", { name: "Details" })).toHaveAttribute("aria-selected", "true")
  })

  it("Details: the grid, clocks, focus row, acceptance, subtasks and description", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    const grid = screen.getByLabelText("Task fields")
    for (const key of ["Priority", "Stage", "Type", "Labels", "Estimate", "Planned", "Runs on", "Project", "Due", "Repeat"]) {
      expect(within(grid).getByText(key)).toBeInTheDocument()
    }
    expect(within(grid).getByText(/^Build · \d+ \/ 3$/)).toBeInTheDocument()
    expect(within(grid).getByText("3h · 1h 10m spent")).toBeInTheDocument()
    expect(within(grid).getByText("Does not repeat")).toBeInTheDocument()
    expect(screen.getByRole("heading", { name: "Clocks" })).toBeInTheDocument()
    expect(screen.getByText("Focus or time it: its minutes count here")).toBeInTheDocument()
    expect(screen.getByText("3 of 4")).toBeInTheDocument()
    expect(screen.getByRole("heading", { name: "Subtasks" })).toBeInTheDocument()
    expect(screen.getByRole("textbox", { name: "Add a subtask" })).toBeInTheDocument()
    expect(screen.getByRole("heading", { name: "Description" })).toBeInTheDocument()
  })

  it("switches tabs: Activity newest first, Runs with Start another run, Changes", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    await userEvent.click(screen.getByRole("tab", { name: /Activity/ }))
    const panel = await screen.findByRole("tabpanel")
    expect(within(panel).getAllByRole("listitem")[0]).toHaveTextContent("finished phase 2")
    await userEvent.click(screen.getByRole("tab", { name: /Runs/ }))
    expect(await screen.findByText("Run 1 · triage")).toBeInTheDocument()
    expect(screen.queryByRole("button", { name: "Start another run" })).not.toBeInTheDocument() // a run is live
    await userEvent.click(screen.getByRole("tab", { name: /Changes/ }))
    expect(await screen.findByText("Sources/Hooks/HookServer.swift")).toBeInTheDocument()
  })

  it("Runs offers Start another run when nothing is running", async () => {
    const client = seededClient()
    const task = client.getQueryData<Task>(["board", "task", "LUNA-45"]) as Task
    client.setQueryData(["board", "task", "LUNA-45"], { ...task, state: "idle", agent: undefined })
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient(client) })
    await title("Hook state hardening")
    await userEvent.click(screen.getByRole("tab", { name: /Runs/ }))
    await userEvent.click(await screen.findByRole("button", { name: "Start another run" }))
    expect(toast).toHaveBeenCalledWith(expect.stringMatching(/comes later/))
  })

  describe("a run waiting on you", () => {
    it("opens on Activity and shows the wait band", async () => {
      render(<TaskInspector taskId="LUNA-44" onClose={() => {}} />, { wrapper: withClient() })
      await title(/Codex in the assistant/)
      expect(screen.getByRole("tab", { name: /Activity/ })).toHaveAttribute("aria-selected", "true")
      expect(screen.getByRole("tab", { name: "Details" })).toHaveAttribute("aria-selected", "false")
      expect(screen.getByRole("region", { name: "Waiting on you" })).toBeInTheDocument()
      expect(screen.getByText("phase 2 of 4")).toBeInTheDocument()
    })

    it("answers with Allow or Deny", async () => {
      render(<TaskInspector taskId="LUNA-44" onClose={() => {}} />, { wrapper: withClient() })
      await title(/Codex in the assistant/)
      await userEvent.click(screen.getByRole("button", { name: "Allow" }))
      expect(answer).toHaveBeenCalledWith({ id: "LUNA-44", answer: "allow" }, expect.anything())
      await userEvent.click(screen.getByRole("button", { name: "Deny" }))
      expect(answer).toHaveBeenLastCalledWith({ id: "LUNA-44", answer: "deny" }, expect.anything())
    })
  })

  it("closes from the close button", async () => {
    const onClose = vi.fn()
    render(<TaskInspector taskId="LUNA-45" onClose={onClose} />, { wrapper: withClient() })
    await userEvent.click(await screen.findByRole("button", { name: "Close the card (esc)" }))
    expect(onClose).toHaveBeenCalled()
  })

  it("closes on Escape", async () => {
    const onClose = vi.fn()
    render(<TaskInspector taskId="LUNA-45" onClose={onClose} />, { wrapper: withClient() })
    await title("Hook state hardening")
    await userEvent.keyboard("{Escape}")
    await waitFor(() => expect(onClose).toHaveBeenCalled())
  })

  it("posts a comment locally from the composer", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await title("Hook state hardening")
    await userEvent.type(screen.getByRole("textbox", { name: "Comment" }), "Looks good{Enter}")
    await userEvent.click(screen.getByRole("tab", { name: /Activity/ }))
    expect(await screen.findByText("Looks good")).toBeInTheDocument()
  })

  it("shows a loading state while the task is pending", () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient(new QueryClient()) })
    expect(screen.getByRole("status", { name: "Loading task" })).toBeInTheDocument()
  })

  it("says so for an unknown task", async () => {
    const client = seededClient()
    client.setQueryData(["board", "task", "NOPE-1"], null)
    render(<TaskInspector taskId="NOPE-1" onClose={() => {}} />, { wrapper: withClient(client) })
    expect(await screen.findByText("Task not found")).toBeInTheDocument()
  })

  it("handles a sparse task: no run, no session buttons, nothing invented", async () => {
    render(<TaskInspector taskId="LUNA-51" onClose={() => {}} />, { wrapper: withClient() })
    expect(await title(/Notch sometimes stays open/)).toBeInTheDocument()
    expect(screen.getByText("Not started")).toBeInTheDocument()
    expect(screen.queryByRole("button", { name: "Open session" })).not.toBeInTheDocument()
    expect(screen.queryByRole("heading", { name: "Clocks" })).not.toBeInTheDocument()
    expect(screen.queryByRole("region", { name: "Waiting on you" })).not.toBeInTheDocument()
  })
})
