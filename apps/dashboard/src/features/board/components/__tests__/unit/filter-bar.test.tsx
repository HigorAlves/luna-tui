import { screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { MOCK_BOARD } from "../../../services/mock-data"
import { renderWithQuery } from "./test-utils"

let search = ""
const replace = vi.fn()
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace }),
  usePathname: () => "/dashboard/board",
}))

import { FilterBar } from "../../filter-bar"

const show = () => renderWithQuery(<FilterBar board={MOCK_BOARD} />)
const lastUrl = () => replace.mock.calls.at(-1)?.[0] as string

beforeEach(() => {
  search = ""
  replace.mockClear()
})

describe("FilterBar", () => {
  it("renders nothing when nothing filters", () => {
    const { container } = show()
    expect(container).toBeEmptyDOMElement()
  })

  it("shows a token per active category: key, value, remove", () => {
    search = "project=pandacode&type=bug,feature"
    show()
    expect(screen.getByText("Project")).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Change project" })).toHaveTextContent("pandacode")
    expect(screen.getByRole("button", { name: "Change type" })).toHaveTextContent("Bug, Feature")
    expect(screen.getByRole("button", { name: "+ Filter" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Save as view" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Clear" })).toBeInTheDocument()
  })

  it("× removes that category only", async () => {
    search = "project=pandacode&type=bug&layout=list"
    show()
    await userEvent.click(screen.getByRole("button", { name: "Remove Project" }))
    expect(lastUrl()).toBe("/dashboard/board?type=bug&layout=list")
  })

  it("a picked view is one View token, and × goes back to Everything", async () => {
    search = "view=agents"
    show()
    expect(screen.getByText("View")).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Change view" })).toHaveTextContent("Agents working")
    expect(screen.queryByRole("button", { name: "Save as view" })).not.toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: "Remove View" }))
    expect(lastUrl()).toBe("/dashboard/board")
  })

  it("shows the text search as a token", async () => {
    search = "q=hook"
    show()
    expect(screen.getByText("Search")).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: "Remove Search" }))
    expect(lastUrl()).toBe("/dashboard/board")
  })

  it("Clear removes every filter and keeps the layout", async () => {
    search = "view=agents&project=pandacode&q=x&layout=list"
    show()
    await userEvent.click(screen.getByRole("button", { name: "Clear" }))
    expect(lastUrl()).toBe("/dashboard/board?layout=list")
  })

  it("a token's value opens the menu on its category", async () => {
    search = "type=bug"
    show()
    await userEvent.click(screen.getByRole("button", { name: "Change type" }))
    expect(screen.getByRole("checkbox", { name: "Feature" })).toBeInTheDocument()
  })

  it("+ Filter opens the menu", async () => {
    search = "type=bug"
    show()
    await userEvent.click(screen.getByRole("button", { name: "+ Filter" }))
    expect(screen.getByRole("textbox", { name: "Filter by…" })).toBeInTheDocument()
  })

  describe("Save as view", () => {
    it("asks for a Name and says where it lands", async () => {
      search = "type=bug"
      show()
      await userEvent.click(screen.getByRole("button", { name: "Save as view" }))
      expect(screen.getByRole("textbox", { name: "Name" })).toHaveAttribute("placeholder", "My view")
      expect(screen.getByText("Lands in the sidebar under Views")).toBeInTheDocument()
      expect(screen.getByRole("button", { name: "Save" })).toBeDisabled()
    })

    it("saves the filter query and shows the saved view", async () => {
      search = "project=pandacode&type=bug&layout=list"
      show()
      await userEvent.click(screen.getByRole("button", { name: "Save as view" }))
      await userEvent.type(screen.getByRole("textbox", { name: "Name" }), "Panda bugs")
      await userEvent.click(screen.getByRole("button", { name: "Save" }))
      await waitFor(() => expect(lastUrl()).toMatch(/^\/dashboard\/board\?layout=list&view=view-\d+$/))
    })

    it("refuses a name the sidebar already has", async () => {
      search = "type=bug"
      show()
      await userEvent.click(screen.getByRole("button", { name: "Save as view" }))
      await userEvent.type(screen.getByRole("textbox", { name: "Name" }), "Due soon")
      expect(screen.getByText("The sidebar has a view by that name")).toBeInTheDocument()
      expect(screen.getByRole("button", { name: "Save" })).toBeDisabled()
    })

    it("shows the error when the service says the name is taken", async () => {
      search = "type=bug"
      show()
      for (let i = 0; i < 2; i++) {
        await userEvent.click(screen.getByRole("button", { name: "Save as view" }))
        await userEvent.type(screen.getByRole("textbox", { name: "Name" }), "Twice")
        await userEvent.click(screen.getByRole("button", { name: "Save" }))
        if (i === 0) await waitFor(() => expect(replace).toHaveBeenCalled())
      }
      expect(await screen.findByText(/“Twice” is taken/)).toBeInTheDocument()
    })
  })
})
