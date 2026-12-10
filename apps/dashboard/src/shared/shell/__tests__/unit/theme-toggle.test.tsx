import { render, screen } from "@testing-library/react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { ThemeToggle } from "../../theme-toggle"

const theme = vi.hoisted(() => ({ resolvedTheme: undefined as string | undefined, setTheme: vi.fn() }))
vi.mock("next-themes", () => ({ useTheme: () => theme }))

describe("ThemeToggle", () => {
  beforeEach(() => theme.setTheme.mockClear())

  // The server renders before the theme is known; the label must not change once it is, or hydration fails.
  it("has the same accessible name before and after the theme resolves", () => {
    theme.resolvedTheme = undefined
    const { unmount } = render(<ThemeToggle />)
    const before = screen.getByRole("button").getAttribute("aria-label")
    unmount()

    theme.resolvedTheme = "dark"
    render(<ThemeToggle />)
    expect(screen.getByRole("button")).toHaveAttribute("aria-label", before)
  })

  it("switches dark to light", () => {
    theme.resolvedTheme = "dark"
    render(<ThemeToggle />)
    screen.getByRole("button").click()
    expect(theme.setTheme).toHaveBeenCalledWith("light")
  })
})
