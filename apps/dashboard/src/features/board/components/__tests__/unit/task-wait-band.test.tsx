import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Task } from "../../../types"
import { TaskWaitBand, parsePhase } from "../../task-wait-band"
import { withClient } from "./board-fixtures"

const answer = vi.fn()
vi.mock("../../../hooks/use-board", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../../../hooks/use-board")>()),
  useAnswerAgent: () => ({ mutate: answer, isPending: false }),
}))

const get = (id: string) => MOCK_BOARD.tasks.find((t) => t.id === id) as Task
beforeEach(() => vi.clearAllMocks())

describe("TaskWaitBand", () => {
  it("shows the amber header, the reason and the phase", () => {
    render(<TaskWaitBand task={get("LUNA-44")} />, { wrapper: withClient() })
    expect(screen.getByText("Waiting on you")).toBeInTheDocument()
    expect(screen.getByText("· tests")).toBeInTheDocument()
    expect(screen.getByText("phase 2 of 4")).toBeInTheDocument()
    expect(screen.getByText("Wants to run xcodebuild test")).toBeInTheDocument()
    expect(screen.getByRole("button", { name: /Open in Sessions/ })).toBeInTheDocument()
  })

  it("Allow and Deny answer the agent", async () => {
    render(<TaskWaitBand task={get("LUNA-44")} />, { wrapper: withClient() })
    await userEvent.click(screen.getByRole("button", { name: "Allow" }))
    expect(answer).toHaveBeenCalledWith({ id: "LUNA-44", answer: "allow" }, expect.anything())
    await userEvent.click(screen.getByRole("button", { name: "Deny" }))
    expect(answer).toHaveBeenLastCalledWith({ id: "LUNA-44", answer: "deny" }, expect.anything())
  })

  it("is not there when nothing waits", () => {
    render(<TaskWaitBand task={get("LUNA-45")} />, { wrapper: withClient() })
    expect(screen.queryByText("Waiting on you")).not.toBeInTheDocument()
  })

  it("reads a phase", () => {
    expect(parsePhase("phase 3 of 5, implement")).toEqual({ i: 3, n: 5, name: "implement" })
    expect(parsePhase("writing criteria")).toBeUndefined()
  })
})
