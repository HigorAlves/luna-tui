import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it, vi } from "vitest"
import { boardKeys } from "../../../hooks/use-board"
import { MOCK_FOUND_REPOS } from "../../../services/mock-data"
import { NewProjectDialog } from "../../new-project-dialog"
import "./test-utils"

function setup(open = true) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Number.POSITIVE_INFINITY } } })
  client.setQueryData(boardKeys.repos, MOCK_FOUND_REPOS)
  const onOpenChange = vi.fn()
  const user = userEvent.setup()
  render(
    <QueryClientProvider client={client}>
      <NewProjectDialog open={open} onOpenChange={onOpenChange} />
    </QueryClientProvider>,
  )
  return { user, onOpenChange }
}

describe("NewProjectDialog", () => {
  it("lists the repos found, grouped by folder, with remote, branch and last commit", () => {
    setup()
    expect(screen.getByText("projects/")).toBeInTheDocument()
    expect(screen.getByText("itafest/")).toBeInTheDocument()
    expect(screen.getByRole("radio", { name: /luna-tui/ })).toHaveTextContent("HigorAlves/luna-tui · main · 2h ago")
    expect(screen.getByRole("radio", { name: /workbench/ })).toHaveTextContent("no remote · 2 mo ago")
    expect(screen.getByText(/Looking in ~\/Developer/)).toBeInTheDocument()
  })

  it("disables a repo that is already a project", () => {
    setup()
    const row = screen.getByRole("radio", { name: /luna-notch/ })
    expect(row).toBeDisabled()
    expect(row).toHaveTextContent("already a project")
  })

  it("keeps Add disabled until a repo is picked, then names the pick", async () => {
    const { user } = setup()
    expect(screen.getByRole("button", { name: "Add project" })).toBeDisabled()
    await user.click(screen.getByRole("radio", { name: /orc/ }))
    expect(screen.getByRole("radio", { name: /orc/ })).toBeChecked()
    expect(screen.getByRole("button", { name: "Add orc" })).toBeEnabled()
  })

  it("does not pick a repo that is already a project", async () => {
    const { user } = setup()
    await user.click(screen.getByRole("radio", { name: /pandacode/ }))
    expect(screen.getByRole("button", { name: "Add project" })).toBeDisabled()
  })

  it("filters by the search box", async () => {
    const { user } = setup()
    await user.type(screen.getByRole("searchbox", { name: "Find a repository" }), "itafest")
    expect(screen.queryByRole("radio", { name: /luna-tui/ })).not.toBeInTheDocument()
    expect(screen.getByRole("radio", { name: /backend/ })).toBeInTheDocument()
  })

  it("adds the pick and closes", async () => {
    const { user, onOpenChange } = setup()
    await user.click(screen.getByRole("radio", { name: /backend/ }))
    await user.click(screen.getByRole("button", { name: "Add backend" }))
    expect(onOpenChange).toHaveBeenCalledWith(false)
  })

  it("Cancel closes", async () => {
    const { user, onOpenChange } = setup()
    await user.click(screen.getByRole("button", { name: /Cancel/ }))
    expect(onOpenChange).toHaveBeenCalledWith(false)
  })
})
