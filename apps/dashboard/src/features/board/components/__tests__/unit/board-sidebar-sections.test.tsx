import { SidebarProvider } from "@hardness/ui/components/sidebar"
import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import { fireEvent, render, screen } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import { boardKeys } from "../../../hooks/use-board"
import { MOCK_BOARD } from "../../../services/mock-data"

let search = "view=agents"
const replace = vi.fn()
vi.mock("next/navigation", () => ({
  useSearchParams: () => new URLSearchParams(search),
  useRouter: () => ({ replace }),
  usePathname: () => "/dashboard/board",
}))

import { BoardSidebarSections } from "../../board-sidebar-sections"

function show() {
  const client = new QueryClient()
  client.setQueryData(boardKeys.board, MOCK_BOARD)
  render(
    <QueryClientProvider client={client}>
      <SidebarProvider>
        <BoardSidebarSections />
      </SidebarProvider>
    </QueryClientProvider>,
  )
}

describe("BoardSidebarSections", () => {
  it("lists views with counts, linking to ?view and marking the current one", () => {
    show()
    const link = screen.getByRole("link", { name: /Agents working/ })
    expect(link).toHaveAttribute("href", "/dashboard/board?view=agents")
    expect(link).toHaveAttribute("aria-current", "page")
    expect(screen.getByRole("link", { name: /Waiting on you/ })).toHaveTextContent("2")
    expect(screen.getByRole("link", { name: /Everything/ })).not.toHaveAttribute("aria-current")
  })

  it("lists projects with their status, linking to ?project", () => {
    show()
    const link = screen.getByRole("link", { name: /luna-notch/ })
    expect(link).toHaveAttribute("href", "/dashboard/board?view=agents&project=luna-notch")
    expect(link).toHaveTextContent("10 open · 2 running · 2 waiting")
  })

  it("lists templates with their estimate", () => {
    show()
    expect(screen.getByText("Weekly release notes")).toBeInTheDocument()
    expect(screen.getByText("30m")).toBeInTheDocument()
  })

  it("New project sets ?new=project", () => {
    show()
    fireEvent.click(screen.getByRole("button", { name: /New project/ }))
    expect(replace).toHaveBeenCalledWith("/dashboard/board?view=agents&new=project", { scroll: false })
  })
})
