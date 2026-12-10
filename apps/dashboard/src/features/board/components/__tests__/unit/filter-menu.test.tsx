import { render, screen, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import "./test-utils"

let search = ""
const replace = vi.fn()
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace }),
  usePathname: () => "/dashboard/board",
}))

import { FilterMenu } from "../../filter-menu"

const show = (start?: "project" | "runs") => render(<FilterMenu board={MOCK_BOARD} start={start} />)
const lastUrl = () => replace.mock.calls.at(-1)?.[0] as string

beforeEach(() => {
  search = ""
  replace.mockClear()
})

describe("FilterMenu", () => {
  it("has the search, the eight categories with their values and the footer", () => {
    search = "project=pandacode"
    show()
    expect(screen.getByRole("textbox", { name: "Filter by…" })).toBeInTheDocument()
    for (const name of ["Project", "Stage", "Type", "Priority", "Label", "Agent", "Runs", "Due"]) {
      expect(screen.getByRole("button", { name: new RegExp(`^${name}`) })).toBeInTheDocument()
    }
    expect(within(screen.getByRole("button", { name: /^Project/ })).getByText("pandacode")).toBeInTheDocument()
    expect(within(screen.getByRole("button", { name: /^Stage/ })).getByText("Any")).toBeInTheDocument()
    expect(screen.getByText("↑↓")).toBeInTheDocument()
    expect(screen.getByText("Counts are what's left with the rest applied")).toBeInTheDocument()
  })

  it("lists a category's options with live counts", () => {
    show()
    const row = screen.getByRole("checkbox", { name: "pandacode" }).closest("label") as HTMLElement
    expect(row).toHaveTextContent("3")
  })

  it("counts what is left with the rest applied", () => {
    search = "project=pandacode"
    show("runs")
    // Of pandacode's three tasks (one Done inside the window), none has a run.
    expect(screen.getByRole("checkbox", { name: "Never run" }).closest("label")).toHaveTextContent("3")
    expect(screen.getByRole("checkbox", { name: "Has a run" }).closest("label")).toHaveTextContent("0")
  })

  it("ticking an option writes it to the URL, several in one category", async () => {
    const user = userEvent.setup()
    search = "project=pandacode"
    show()
    await user.click(screen.getByRole("checkbox", { name: "site" }))
    expect(lastUrl()).toBe("/dashboard/board?project=pandacode%2Csite")
  })

  it("unticking removes it, and the empty category from the URL", async () => {
    const user = userEvent.setup()
    search = "project=pandacode&view=agents"
    show()
    await user.click(screen.getByRole("checkbox", { name: "pandacode" }))
    expect(lastUrl()).toBe("/dashboard/board?view=agents")
  })

  it("the rail switches category", async () => {
    const user = userEvent.setup()
    show()
    await user.click(screen.getByRole("button", { name: /^Runs/ }))
    expect(screen.getByRole("checkbox", { name: "Running now" })).toBeInTheDocument()
    expect(screen.queryByRole("checkbox", { name: "pandacode" })).not.toBeInTheDocument()
  })

  it("opens on the category it is given", () => {
    show("runs")
    expect(screen.getByRole("checkbox", { name: "Waiting on you" })).toBeInTheDocument()
  })

  it("keys: right arrow changes category, down moves, space ticks", async () => {
    const user = userEvent.setup()
    show()
    const field = screen.getByRole("textbox", { name: "Filter by…" })
    await user.click(field)
    await user.keyboard("{ArrowRight}")
    expect(screen.getByRole("checkbox", { name: "Intake" })).toBeInTheDocument()
    await user.keyboard("{ArrowDown}{ }")
    expect(lastUrl()).toBe("/dashboard/board?stage=triage")
    await user.keyboard("{ArrowLeft}")
    expect(screen.getByRole("checkbox", { name: "luna-notch" })).toBeInTheDocument()
  })

  it("keys: enter ticks the highlighted option, up from the first wraps round", async () => {
    const user = userEvent.setup()
    show("runs")
    await user.click(screen.getByRole("textbox", { name: "Filter by…" }))
    await user.keyboard("{ArrowUp}{Enter}")
    expect(lastUrl()).toBe("/dashboard/board?runs=never")
  })

  it("typing searches every category and shows which one a row is in", async () => {
    const user = userEvent.setup()
    show()
    await user.type(screen.getByRole("textbox", { name: "Filter by…" }), "bug")
    const row = screen.getByRole("checkbox", { name: "Bug" }).closest("label") as HTMLElement
    expect(row).toHaveTextContent("Type")
    expect(screen.queryByRole("checkbox", { name: "pandacode" })).not.toBeInTheDocument()
    await user.keyboard("{Enter}")
    expect(lastUrl()).toBe("/dashboard/board?type=bug")
  })

  it("says so when nothing matches", async () => {
    const user = userEvent.setup()
    show()
    await user.type(screen.getByRole("textbox", { name: "Filter by…" }), "zzzz")
    expect(screen.getByText("No option matches.")).toBeInTheDocument()
  })
})
