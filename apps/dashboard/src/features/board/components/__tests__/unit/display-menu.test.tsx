import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import "./test-utils"

let search = ""
const replace = vi.fn()
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace }),
  usePathname: () => "/dashboard/board",
}))

import { DisplayMenu } from "../../display-menu"

const lastUrl = () => replace.mock.calls.at(-1)?.[0] as string

beforeEach(() => {
  search = ""
  replace.mockClear()
})

describe("DisplayMenu", () => {
  it("has Board selected, the three rows and the switches", () => {
    render(<DisplayMenu />)
    expect(screen.getByRole("radio", { name: "Board" })).toBeChecked()
    expect(screen.getByRole("radio", { name: "List" })).not.toBeChecked()
    expect(screen.getByRole("button", { name: /Group by/ })).toHaveTextContent("Stage")
    expect(screen.getByRole("button", { name: /Order/ })).toHaveTextContent("Priority, then yours")
    expect(screen.getByRole("button", { name: /Done shown/ })).toHaveTextContent("This week")
    expect(screen.getByRole("switch", { name: "Runs on cards" })).toBeChecked()
    expect(screen.getByRole("switch", { name: "Cost" })).not.toBeChecked()
    expect(screen.getByText("On cards")).toBeInTheDocument()
  })

  it("no longer has the Show Done expanded switch", () => {
    render(<DisplayMenu />)
    expect(screen.queryByText("Show Done expanded")).not.toBeInTheDocument()
  })

  it("List writes layout=list", async () => {
    render(<DisplayMenu />)
    await userEvent.click(screen.getByRole("radio", { name: "List" }))
    expect(lastUrl()).toBe("/dashboard/board?layout=list")
  })

  it("reads the layout from the URL and keeps other params", async () => {
    search = "layout=list&view=agents"
    render(<DisplayMenu />)
    expect(screen.getByRole("radio", { name: "List" })).toBeChecked()
    await userEvent.click(screen.getByRole("radio", { name: "Board" }))
    expect(lastUrl()).toBe("/dashboard/board?view=agents")
  })

  it("Group by lists Stage, Project, Type, Agent, Priority, Label and writes the pick", async () => {
    render(<DisplayMenu />)
    await userEvent.click(screen.getByRole("button", { name: /Group by/ }))
    expect(screen.getAllByRole("radio", { name: /^(Stage|Project|Type|Agent|Priority|Label)$/ }).map((r) => r.textContent)).toEqual(["Stage", "Project", "Type", "Agent", "Priority", "Label"])
    await userEvent.click(screen.getByRole("radio", { name: "Project" }))
    expect(lastUrl()).toBe("/dashboard/board?group=project")
  })

  it("Order and Done shown write theirs", async () => {
    render(<DisplayMenu />)
    await userEvent.click(screen.getByRole("button", { name: /Order/ }))
    for (const name of ["Priority, then yours", "Manual", "Updated", "Priority", "Created"]) expect(screen.getByRole("radio", { name })).toBeInTheDocument()
    await userEvent.click(screen.getByRole("radio", { name: "Updated" }))
    expect(lastUrl()).toBe("/dashboard/board?order=updated")
    await userEvent.click(screen.getByRole("button", { name: /Done shown/ }))
    await userEvent.click(screen.getByRole("radio", { name: "None" }))
    expect(lastUrl()).toBe("/dashboard/board?done=none")
  })

  it("the switches write runs=0 and cost=1", async () => {
    render(<DisplayMenu />)
    await userEvent.click(screen.getByRole("switch", { name: "Runs on cards" }))
    expect(lastUrl()).toBe("/dashboard/board?runs=0")
    await userEvent.click(screen.getByRole("switch", { name: "Cost" }))
    expect(lastUrl()).toBe("/dashboard/board?cost=1")
  })

  it("On cards chips toggle a property", async () => {
    render(<DisplayMenu />)
    const names = ["ID", "Project", "Labels", "Estimate", "PR", "Type", "Agent", "Branch", "Effort", "Updated"]
    for (const n of names) expect(screen.getByRole("button", { name: n })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "ID" })).toHaveAttribute("aria-pressed", "true")
    expect(screen.getByRole("button", { name: "Branch" })).toHaveAttribute("aria-pressed", "false")
    await userEvent.click(screen.getByRole("button", { name: "Branch" }))
    expect(new URLSearchParams(lastUrl().split("?")[1]).get("cards")?.split(",")).toContain("branch")
    await userEvent.click(screen.getByRole("button", { name: "ID" }))
    expect(new URLSearchParams(lastUrl().split("?")[1]).get("cards")?.split(",")).not.toContain("id")
  })
})
