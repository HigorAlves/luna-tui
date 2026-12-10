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

  it("shows the browser's theme once hydrated and switches dark to light", async () => {
    await hydrateIn("dark")
    const button = screen.getByRole("button", { name: "Switch to light theme" })
    await act(async () => button.click())
    expect(theme.setTheme).toHaveBeenCalledWith("light")
  })
})
