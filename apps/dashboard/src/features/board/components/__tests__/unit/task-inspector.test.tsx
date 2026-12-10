import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { QueryClient } from "@tanstack/react-query"
import { describe, expect, it, vi } from "vitest"
import { boardService } from "../../../services/board-service"
import { TaskInspector } from "../../task-inspector"
import { seededClient, withClient } from "./board-fixtures"

vi.mock("next/navigation", () => ({ usePathname: () => "/dashboard/board", useRouter: () => ({ push: vi.fn() }) }))

describe("TaskInspector", () => {
  it("marks unseen evidence seen when it opens, and leaves others alone", async () => {
    const seen = vi.spyOn(boardService, "markEvidenceSeen").mockResolvedValue({} as never)
    const { unmount } = render(<TaskInspector taskId="LUNA-42" onClose={() => {}} />, { wrapper: withClient() })
    await screen.findByRole("heading", { name: "Multi-select question cards" })
    expect(seen).toHaveBeenCalledWith("LUNA-42")
    unmount()
    seen.mockClear()
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await screen.findByRole("heading", { name: "Hook state hardening" })
    expect(seen).not.toHaveBeenCalled()
    seen.mockRestore()
  })

  it("sits beside the board: no backdrop over it", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await screen.findByRole("heading", { name: "Hook state hardening" })
    expect(document.querySelector("[data-slot=sheet-overlay], .fixed.inset-0.bg-black\\/10")).toBeNull()
  })

  it("renders nothing visible without a task id", () => {
    render(<TaskInspector taskId={null} onClose={() => {}} />, { wrapper: withClient() })
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument()
  })

  it("shows the header, chips and the agent card", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    expect(await screen.findByRole("heading", { name: "Hook state hardening" })).toBeInTheDocument()
    expect(screen.getByText("LUNA-45")).toBeInTheDocument()
    expect(screen.getByRole("link", { name: /Open full page/ })).toHaveAttribute("href", "/dashboard/board/tasks/LUNA-45")
    expect(screen.getByText(/phase 3 of 5/)).toBeInTheDocument()
    expect(screen.getByText(/\$1\.42 of \$5/)).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Open session" })).toBeInTheDocument()
  })

  it("switches tabs and shows counts", async () => {
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient() })
    await screen.findByRole("heading", { name: "Hook state hardening" })
    expect(screen.getByRole("tab", { name: /Activity 5/ })).toBeInTheDocument()
    expect(screen.getByRole("tab", { name: /Runs 2/ })).toBeInTheDocument()
    expect(screen.getByRole("tab", { name: /Changes 3/ })).toBeInTheDocument()
    expect(screen.getByText("3 of 4")).toBeInTheDocument() // Details is first
    await userEvent.click(screen.getByRole("tab", { name: /Changes/ }))
    expect(await screen.findByText("Sources/Hooks/HookServer.swift")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("tab", { name: /Runs/ }))
    expect(await screen.findByText("Run 1 · triage")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("tab", { name: "Timeline" }))
    expect(await screen.findByText("5h 37m waiting on you")).toBeInTheDocument()
  })

  it("closes from the close button", async () => {
    const onClose = vi.fn()
    render(<TaskInspector taskId="LUNA-45" onClose={onClose} />, { wrapper: withClient() })
    await userEvent.click(await screen.findByRole("button", { name: "Close" }))
    expect(onClose).toHaveBeenCalled()
  })

  it("closes on Escape", async () => {
    const onClose = vi.fn()
    render(<TaskInspector taskId="LUNA-45" onClose={onClose} />, { wrapper: withClient() })
    await screen.findByRole("heading", { name: "Hook state hardening" })
    await userEvent.keyboard("{Escape}")
    expect(onClose).toHaveBeenCalled()
  })

  it("shows a loading state while the task is pending", () => {
    const client = new QueryClient()
    render(<TaskInspector taskId="LUNA-45" onClose={() => {}} />, { wrapper: withClient(client) })
    expect(screen.getByRole("status", { name: "Loading task" })).toBeInTheDocument()
  })

  it("says so for an unknown task", async () => {
    const client = seededClient()
    client.setQueryData(["board", "task", "NOPE-1"], null)
    render(<TaskInspector taskId="NOPE-1" onClose={() => {}} />, { wrapper: withClient(client) })
    expect(await screen.findByText("Task not found")).toBeInTheDocument()
  })

  it("handles a sparse task", async () => {
    render(<TaskInspector taskId="LUNA-51" onClose={() => {}} />, { wrapper: withClient() })
    expect(await screen.findByRole("heading", { name: /Notch sometimes stays open/ })).toBeInTheDocument()
    expect(screen.queryByRole("button", { name: "Open session" })).not.toBeInTheDocument()
  })
})
