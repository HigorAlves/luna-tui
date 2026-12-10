import { SidebarProvider } from "@hardness/ui/components/sidebar"
import { render, screen } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import { AppSidebar } from "../../app-sidebar"

vi.mock("next/navigation", () => ({ usePathname: () => "/dashboard/git" }))

describe("AppSidebar", () => {
  it("links every screen and marks the current one", () => {
    render(
      <SidebarProvider>
        <AppSidebar />
      </SidebarProvider>,
    )
    for (const [name, href] of [
      ["Board", "/dashboard/board"],
      ["Git", "/dashboard/git"],
      ["Jira", "/dashboard/jira"],
      ["Integrations", "/dashboard/integrations"],
      ["Settings", "/dashboard/settings"],
    ]) {
      expect(screen.getByRole("link", { name })).toHaveAttribute("href", href)
    }
    expect(screen.getByRole("link", { name: "Git" })).toHaveAttribute("aria-current", "page")
    expect(screen.getByRole("link", { name: "Board" })).not.toHaveAttribute("aria-current")
  })
})
