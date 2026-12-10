import { render, screen, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it, vi } from "vitest"
import { DEFAULT_DISPLAY, type DisplaySettings } from "../../../lib/display"
import { MOCK_BOARD } from "../../../services/mock-data"
import "./test-utils"
import { BoardList } from "../../board-list"

const task = (id: string) => MOCK_BOARD.tasks.find((t) => t.id === id)!
const show = (ids: string[], display: Partial<DisplaySettings> = {}, onOpenTask = vi.fn(), extra: Record<string, unknown> = {}) => {
  render(<BoardList board={MOCK_BOARD} tasks={ids.map(task)} display={{ ...DEFAULT_DISPLAY, layout: "list", ...display }} onOpenTask={onOpenTask} {...extra} />)
  return onOpenTask
}
const row = (id: string) => screen.getByText(id).closest("li") as HTMLElement

describe("BoardList", () => {
  it("groups the tasks under their stage as sections with a count", () => {
    show(["LUNA-51", "LUNA-45", "LUNA-44"])
    const build = screen.getByRole("region", { name: /Build/ })
    expect(within(build).getByText("2")).toBeInTheDocument()
    expect(within(build).getAllByRole("listitem")).toHaveLength(2)
    expect(screen.getByRole("region", { name: /Intake/ })).toBeInTheDocument()
    expect(screen.queryByRole("region", { name: /Verify/ })).not.toBeInTheDocument()
  })

  it("a row has the id, title, type icon, time, run line, and priority", () => {
    show(["LUNA-45"])
    const r = row("LUNA-45")
    expect(within(r).getByText("Hook state hardening")).toBeInTheDocument()
    expect(within(r).getByRole("img", { name: "Bug" })).toBeInTheDocument()
    expect(within(r).getByText("3h")).toBeInTheDocument()
    expect(within(r).getByText("Claude Code · Edit HookServer.swift · 3/5")).toBeInTheDocument()
    expect(within(r).getByRole("img", { name: "Urgent" })).toBeInTheDocument()
  })

  it("shows a pull request chip", () => {
    show(["LUNA-40"])
    expect(within(row("LUNA-40")).getByText(/PR #27/)).toBeInTheDocument()
  })

  it("shows no type icon for a plain task and no run line without a run", () => {
    show(["LUNA-52"])
    const r = row("LUNA-52")
    expect(within(r).queryByRole("img", { name: "Task" })).not.toBeInTheDocument()
    expect(within(r).queryByText(/·/)).not.toBeInTheDocument()
  })

  it("strikes a Done task through", () => {
    show(["LUNA-28"])
    expect(screen.getByRole("button", { name: /Sparkle appcast/ })).toHaveClass("line-through")
  })

  it("opens a task from its title", async () => {
    const onOpenTask = show(["LUNA-51"])
    await userEvent.click(screen.getByRole("button", { name: /Notch sometimes stays open/ }))
    expect(onOpenTask).toHaveBeenCalledWith("LUNA-51")
  })

  it("marks the open task", () => {
    show(["LUNA-51", "LUNA-52"], {}, vi.fn(), { openTaskId: "LUNA-52" })
    expect(row("LUNA-52")).toHaveAttribute("aria-current", "true")
    expect(row("LUNA-51")).not.toHaveAttribute("aria-current")
  })

  it("groups the way Display says, leaving empty groups out", () => {
    show(["LUNA-51", "PAN-8", "LUNA-52"], { groupBy: "project" })
    expect(screen.getByRole("region", { name: /luna-notch/ })).toBeInTheDocument()
    expect(screen.getByRole("region", { name: /pandacode/ })).toBeInTheDocument()
    expect(screen.getByRole("region", { name: /site/ })).toBeInTheDocument()
    expect(screen.queryByRole("region", { name: /No project/ })).not.toBeInTheDocument()
  })

  it("has a done toggle only when it can act", async () => {
    const onToggleDone = vi.fn()
    show(["LUNA-51"], {}, vi.fn(), { onToggleDone })
    await userEvent.click(screen.getByRole("button", { name: "Mark as done" }))
    expect(onToggleDone).toHaveBeenCalledWith(expect.objectContaining({ id: "LUNA-51" }))
  })

  it("says so when nothing matches", () => {
    show([])
    expect(screen.getByText("No task matches.")).toBeInTheDocument()
  })
})
