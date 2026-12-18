import { render } from "@testing-library/react"
import { describe, expect, it } from "vitest"
import { Glyph, Mark, Wordmark } from "@/components/brand"

describe("brand", () => {
  it("Mark renders an svg hidden from assistive tech", () => {
    const { container } = render(<Mark />)
    const svg = container.querySelector("svg")!
    expect(svg.getAttribute("aria-hidden")).toBe("true")
  })
  it("Mark honours size and appearance", () => {
    const { container } = render(<Mark size={64} appearance="dark" />)
    expect(container.querySelector("svg")!.getAttribute("width")).toBe("64")
    expect(container.innerHTML).toContain("#141418")
  })
  it("Glyph follows currentColor", () => {
    const { container } = render(<Glyph />)
    expect(container.innerHTML).toContain("currentColor")
  })
  it("Wordmark pairs the mark with the name", () => {
    const { container } = render(<Wordmark />)
    expect(container.textContent).toBe("Luna")
    expect(container.querySelector("svg")).not.toBeNull()
  })
})
