import { render, screen } from "@testing-library/react"
import { describe, expect, it } from "vitest"
import { AppBrand } from "../../app-brand"

describe("AppBrand", () => {
  it("shows the Luna mark and the name Luna", () => {
    const { container } = render(<AppBrand />)
    expect(screen.getByText("Luna")).toBeInTheDocument()
    const mark = container.querySelector("svg[data-slot=luna-mark]")
    expect(mark).not.toBeNull()
    expect(mark?.innerHTML).toContain("linearGradient")
  })
})
