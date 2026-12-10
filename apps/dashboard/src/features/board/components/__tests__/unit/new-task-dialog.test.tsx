import { QueryClientProvider } from "@tanstack/react-query"
import { screen, waitFor, within } from "@testing-library/react"
import { render } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { boardKeys } from "../../../hooks/use-board"
import { MOCK_BOARD } from "../../../services/mock-data"
import { QueryClient } from "@tanstack/react-query"
import { NewTaskDialog } from "../../new-task-dialog"
import { HIDDEN } from "./test-utils"

const mutateAsync = vi.fn()
vi.mock("../../../hooks/use-board", async (orig) => ({
  ...(await orig<typeof import("../../../hooks/use-board")>()),
  useCreateTask: () => ({ mutateAsync, isPending: false }),
}))

function setup(defaultProjectId?: string) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Number.POSITIVE_INFINITY } } })
  client.setQueryData(boardKeys.board, MOCK_BOARD)
  const onOpenChange = vi.fn()
  const user = userEvent.setup()
  render(
    <QueryClientProvider client={client}>
      <NewTaskDialog open onOpenChange={onOpenChange} defaultProjectId={defaultProjectId} />
    </QueryClientProvider>,
  )
  const title = screen.getByRole("textbox", { name: "Title" })
  return { user, onOpenChange, title }
}

const sent = () => mutateAsync.mock.calls.at(-1)?.[0]

beforeEach(() => {
  mutateAsync.mockReset()
  mutateAsync.mockResolvedValue({ id: "LUNA-99", title: "x" })
})

describe("NewTaskDialog", () => {
  it("starts on the project it was opened for", () => {
    setup("pandacode")
    expect(within(screen.getByRole("navigation", { name: "Breadcrumb", hidden: true })).getByText("pandacode")).toBeInTheDocument()
  })

  it("fills the chips from tokens and sends a clean title", async () => {
    const { user, title } = setup()
    await user.type(title, "Hook never lets go #hooks @luna-notch =3h !1 tomorrow")
    expect(screen.getByRole("button", { name: "Priority: Urgent" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Project: luna-notch" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Estimate: 3h" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Planned: Tomorrow" })).toBeInTheDocument()
    expect(screen.getByText("hooks")).toBeInTheDocument()

    await user.click(screen.getByRole("button", { name: /^Create$/ }))
    await waitFor(() => expect(mutateAsync).toHaveBeenCalled())
    expect(sent()).toMatchObject({
      title: "Hook never lets go",
      projectId: "luna-notch",
      labels: ["hooks"],
      priority: "urgent",
      estimate: "3h",
      triage: false,
    })
    expect(sent().planned).toMatch(/^\d{4}-\d{2}-\d{2}$/)
  })

  it("does not create without a title", async () => {
    const { user } = setup()
    expect(screen.getByRole("button", { name: /^Create$/ })).toBeDisabled()
    await user.keyboard("{Meta>}{Enter}{/Meta}")
    expect(mutateAsync).not.toHaveBeenCalled()
  })

  it("creates on Cmd+Enter", async () => {
    const { user, title } = setup()
    await user.type(title, "One @luna-notch")
    await user.keyboard("{Meta>}{Enter}{/Meta}")
    await waitFor(() => expect(mutateAsync).toHaveBeenCalledTimes(1))
    expect(sent()).toMatchObject({ title: "One", triage: false })
  })

  it("triages on Cmd+Shift+Enter", async () => {
    const { user, title } = setup()
    await user.type(title, "Two @luna-notch")
    await user.keyboard("{Meta>}{Shift>}{Enter}{/Shift}{/Meta}")
    await waitFor(() => expect(mutateAsync).toHaveBeenCalledTimes(1))
    expect(sent()).toMatchObject({ title: "Two", triage: true })
  })

  it("closes after a create", async () => {
    const { user, title, onOpenChange } = setup()
    await user.type(title, "Done")
    await user.click(screen.getByRole("button", { name: /^Create$/ }))
    await waitFor(() => expect(onOpenChange).toHaveBeenCalledWith(false))
  })

  it("with no project: no agent row and no Create and triage", () => {
    setup()
    expect(screen.queryByText(/Claude Code/)).not.toBeInTheDocument()
    expect(screen.queryByText(/Pick its folder/)).not.toBeInTheDocument()
    expect(screen.queryByRole("button", { name: /Create and triage/ })).not.toBeInTheDocument()
  })

  it("with a project that has a folder: the agent row and Create and triage", async () => {
    const { user, title } = setup()
    await user.type(title, "Task @luna-notch")
    expect(screen.getByText(/Claude Code/)).toBeInTheDocument()
    expect(screen.getByText(/Edits allowed/)).toBeInTheDocument()
    await user.click(screen.getByRole("button", { name: /Create and triage/ }))
    await waitFor(() => expect(sent()).toMatchObject({ triage: true, projectId: "luna-notch" }))
  })

  it("with a project without a folder: asks for its folder, no Create and triage", async () => {
    const { user, title } = setup()
    await user.type(title, "Task @site")
    expect(screen.getByText("Pick its folder to run an agent")).toBeInTheDocument()
    expect(screen.queryByText(/Claude Code/)).not.toBeInTheDocument()
    expect(screen.queryByRole("button", { name: /Create and triage/ })).not.toBeInTheDocument()
  })

  it("Create more keeps the sheet open, with project and priority kept", async () => {
    const { user, title, onOpenChange } = setup()
    await user.click(screen.getByRole("switch", { name: /Create more/ }))
    await user.type(title, "First @luna-notch !2")
    await user.click(screen.getByRole("button", { name: /^Create$/ }))
    await waitFor(() => expect(mutateAsync).toHaveBeenCalled())
    await waitFor(() => expect(screen.getByRole("textbox", { name: "Title" })).toHaveValue(""))
    expect(onOpenChange).not.toHaveBeenCalledWith(false)
    expect(screen.getByRole("button", { name: "Project: luna-notch" })).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Priority: High" })).toBeInTheDocument()
  })

  it("collects criteria and subtasks", async () => {
    const { user, title } = setup()
    await user.type(title, "With lists")
    await user.click(screen.getByRole("button", { name: "Add a criterion" }))
    await user.keyboard("It closes")
    await user.click(screen.getByRole("button", { name: "Add a subtask" }))
    await user.keyboard("Trace it")
    await user.click(screen.getByRole("button", { name: /^Create$/ }))
    await waitFor(() => expect(mutateAsync).toHaveBeenCalled())
    expect(sent()).toMatchObject({ criteria: ["It closes"], subtasks: ["Trace it"] })
  })

  it("shows the description writer as coming later", () => {
    setup()
    expect(screen.getByRole("button", { name: /Write them from the description/ })).toBeDisabled()
  })

  it("a template fills the estimate and the empty title", async () => {
    const { user } = setup()
    await user.click(screen.getByRole("button", { name: "From a template" }))
    await user.click(screen.getByRole("option", { name: /Weekly release notes/, ...HIDDEN }))
    expect(screen.getByRole("textbox", { name: "Title" })).toHaveValue("Weekly release notes")
    expect(screen.getByRole("button", { name: "Estimate: 30m" })).toBeInTheDocument()
  })

  it("picks a priority from its list by number", async () => {
    const { user } = setup()
    await user.click(screen.getByRole("button", { name: /^Priority/ }))
    await user.keyboard("2")
    expect(screen.getByRole("button", { name: "Priority: High" })).toBeInTheDocument()
    expect(within(document.body).queryByRole("listbox", HIDDEN)).not.toBeInTheDocument()
  })
})
