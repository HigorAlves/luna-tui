import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { fireEvent, render, screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { useState } from "react"
import { afterEach, describe, expect, it, vi } from "vitest"
import { boardService } from "../../../services/board-service"
import { MOCK_BOARD } from "../../../services/mock-data"
import { QuickAdd, formatEstimate } from "../../quick-add"
import "./test-utils"

afterEach(() => vi.restoreAllMocks())

function show(openSheet = vi.fn(), startOpen = false) {
  function Host() {
    const [open, setOpen] = useState(startOpen)
    return <QuickAdd projects={MOCK_BOARD.projects} defaultProjectId="luna-notch" open={open} onOpenChange={setOpen} onOpenSheet={openSheet} />
  }
  render(
    <QueryClientProvider client={new QueryClient()}>
      <Host />
    </QueryClientProvider>,
  )
  return openSheet
}

describe("formatEstimate", () => {
  it("minutes and hours", () => {
    expect(formatEstimate(45)).toBe("45m")
    expect(formatEstimate(180)).toBe("3h")
    expect(formatEstimate(90)).toBe("1h 30m")
  })
})

describe("QuickAdd", () => {
  it("is a button that opens an inline field with the hint", async () => {
    show()
    await userEvent.click(screen.getByRole("button", { name: /Add to Intake/ }))
    expect(screen.getByPlaceholderText("Task title")).toHaveFocus()
    expect(screen.getByText("↩ create · ⇧↩ open the sheet · esc")).toBeInTheDocument()
  })

  it("creates a task from its tokens on return, and stays open for the next", async () => {
    const create = vi.spyOn(boardService, "createTask")
    show(vi.fn(), true)
    await userEvent.type(screen.getByPlaceholderText("Task title"), "Fix the hook #bug @site =45m !1{Enter}")
    await waitFor(() => expect(create).toHaveBeenCalled())
    expect(create.mock.calls[0][0]).toMatchObject({ title: "Fix the hook", projectId: "site", labels: ["bug"], estimate: "45m", priority: "urgent" })
    expect(screen.getByPlaceholderText("Task title")).toHaveValue("")
  })

  it("uses the default project without an @token", async () => {
    const create = vi.spyOn(boardService, "createTask")
    show(vi.fn(), true)
    await userEvent.type(screen.getByPlaceholderText("Task title"), "Plain{Enter}")
    await waitFor(() => expect(create).toHaveBeenCalled())
    expect(create.mock.calls[0][0].projectId).toBe("luna-notch")
  })

  it("an empty title creates nothing", async () => {
    const create = vi.spyOn(boardService, "createTask")
    show(vi.fn(), true)
    await userEvent.type(screen.getByPlaceholderText("Task title"), "#only{Enter}")
    expect(create).not.toHaveBeenCalled()
  })

  it("⇧↩ opens the sheet", async () => {
    const openSheet = show(vi.fn(), true)
    await userEvent.type(screen.getByPlaceholderText("Task title"), "x")
    fireEvent.keyDown(screen.getByPlaceholderText("Task title"), { key: "Enter", shiftKey: true })
    expect(openSheet).toHaveBeenCalled()
    expect(screen.getByRole("button", { name: /Add to Intake/ })).toBeInTheDocument()
  })

  it("esc closes it", async () => {
    show(vi.fn(), true)
    await userEvent.type(screen.getByPlaceholderText("Task title"), "{Escape}")
    expect(screen.getByRole("button", { name: /Add to Intake/ })).toBeInTheDocument()
  })
})
