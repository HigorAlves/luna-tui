import { act, screen } from "@testing-library/react"
import { hydrateRoot } from "react-dom/client"
import { renderToString } from "react-dom/server"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { ThemeToggle } from "../../theme-toggle"

const theme = vi.hoisted(() => ({ resolvedTheme: undefined as string | undefined, setTheme: vi.fn() }))
vi.mock("next-themes", () => ({ useTheme: () => theme }))

/** Renders on the "server" (theme unknown), then hydrates in a "browser" that knows it. */
async function hydrateIn(clientTheme: string) {
  theme.resolvedTheme = undefined
  const container = document.createElement("div")
  container.innerHTML = renderToString(<ThemeToggle />)
  document.body.appendChild(container)
  theme.resolvedTheme = clientTheme
  const errors: unknown[] = []
  await act(async () => {
    hydrateRoot(container, <ThemeToggle />, { onRecoverableError: (e) => errors.push(e) })
  })
  return errors
}

describe("ThemeToggle", () => {
  beforeEach(() => {
    theme.setTheme.mockClear()
    document.body.innerHTML = ""
  })

  it("hydrates without a mismatch when the browser is in dark mode", async () => {
    const consoleError = vi.spyOn(console, "error").mockImplementation(() => {})
    const errors = await hydrateIn("dark")
    expect(errors).toEqual([])
    expect(consoleError).not.toHaveBeenCalled()
    consoleError.mockRestore()
  })

  it("shows the sun in dark mode once hydrated and switches to light", async () => {
    await hydrateIn("dark")
    const button = screen.getByRole("button", { name: "Toggle theme" })
    expect(button.querySelector(".lucide-sun")).not.toBeNull()
    await act(async () => button.click())
    expect(theme.setTheme).toHaveBeenCalledWith("light")
  })

  it("expands the new theme from the button, instantly under Reduce Motion", async () => {
    window.matchMedia = vi.fn((query: string) => ({
      matches: query === "(prefers-reduced-motion: reduce)",
      media: query,
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
    })) as unknown as typeof window.matchMedia
    const animate = vi.fn(() => ({ cancel: vi.fn() }))
    document.documentElement.animate = animate as unknown as typeof document.documentElement.animate
    document.startViewTransition = vi.fn((update: () => void) => {
      update()
      return { ready: Promise.resolve(), finished: Promise.resolve(), updateCallbackDone: Promise.resolve() }
    }) as unknown as typeof document.startViewTransition

    await hydrateIn("light")
    await act(async () => screen.getByRole("button", { name: "Toggle theme" }).click())
    expect(document.startViewTransition).toHaveBeenCalled()
    expect(animate).toHaveBeenCalledWith(expect.anything(), expect.objectContaining({ duration: 0 }))
    expect(theme.setTheme).toHaveBeenCalledWith("dark")
  })
})
