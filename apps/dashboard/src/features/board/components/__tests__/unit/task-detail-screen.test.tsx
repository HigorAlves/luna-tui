import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it, vi } from "vitest"
import { TaskDetailScreen } from "../../task-detail-screen"
import { MOCK_BOARD } from "../../../services/mock-data"
import { withClient } from "./board-fixtures"

vi.mock("next/navigation", () => ({ usePathname: () => "/dashboard/board/tasks/LUNA-45", useRouter: () => ({ push: vi.fn() }) }))

const open = MOCK_BOARD.tasks.filter((t) => t.stage !== "done")

describe("TaskDetailScreen", () => {
  it("shows the breadcrumb, position and the page sections", async () => {
    render(<TaskDetailScreen taskId="LUNA-45" />, { wrapper: withClient() })
    expect(await screen.findByRole("heading", { name: "Hook state hardening" })).toBeInTheDocument()
    const idx = open.findIndex((t) => t.id === "LUNA-45")
    expect(screen.getByText(`${idx + 1} of ${open.length}`)).toBeInTheDocument()
    expect(screen.getByRole("link", { name: "Board" })).toHaveAttribute("href", "/dashboard/board")
    expect(screen.getByText("Acceptance criteria")).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Stop" })).toBeInTheDocument()
    expect(screen.getByText("Properties")).toBeInTheDocument()
    expect(screen.getByText("bug/PLAT-412")).toBeInTheDocument()
  })

  it("links previous and next through the open tasks in board order", async () => {
    render(<TaskDetailScreen taskId="LUNA-45" />, { wrapper: withClient() })
    await screen.findByRole("heading", { name: "Hook state hardening" })
    const idx = open.findIndex((t) => t.id === "LUNA-45")
    expect(screen.getByRole("link", { name: "Previous task" })).toHaveAttribute("href", `/dashboard/board/tasks/${open[idx - 1]!.id}`)
    expect(screen.getByRole("link", { name: "Next task" })).toHaveAttribute("href", `/dashboard/board/tasks/${open[idx + 1]!.id}`)
  })

  it("has no previous link on the first task", async () => {
    render(<TaskDetailScreen taskId={open[0]!.id} />, { wrapper: withClient() })
    await screen.findByRole("heading", { name: open[0]!.title })
    expect(screen.queryByRole("link", { name: "Previous task" })).not.toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Previous task" })).toBeDisabled()
  })

  it("switches to the timeline tab and posts a comment locally", async () => {
    render(<TaskDetailScreen taskId="LUNA-45" />, { wrapper: withClient() })
    await screen.findByRole("heading", { name: "Hook state hardening" })
    await userEvent.type(screen.getByRole("textbox", { name: "Comment" }), "Looks good{Enter}")
    expect(await screen.findByText("Looks good")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("tab", { name: "Timeline" }))
    expect(screen.getByText("Phase 3 of 5, implement")).toBeInTheDocument()
  })

  it("says so for an unknown task", async () => {
    const client = (await import("./board-fixtures")).seededClient()
    client.setQueryData(["board", "task", "NOPE-1"], null)
    render(<TaskDetailScreen taskId="NOPE-1" />, { wrapper: withClient(client) })
    expect(await screen.findByText("Task not found")).toBeInTheDocument()
  })
})
