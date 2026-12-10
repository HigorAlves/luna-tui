import { describe, expect, it } from "vitest"
import { NAV_SECTIONS, navItemFor } from "../../nav.const"

describe("NAV_SECTIONS", () => {
  it("lists the workspace screens, then settings", () => {
    expect(NAV_SECTIONS.map((s) => s.items.map((i) => [i.title, i.href]))).toEqual([
      [
        ["Board", "/dashboard/board"],
        ["Git", "/dashboard/git"],
        ["Jira", "/dashboard/jira"],
      ],
      [
        ["Integrations", "/dashboard/integrations"],
        ["Settings", "/dashboard/settings"],
      ],
    ])
  })
})

describe("navItemFor", () => {
  it("matches a nested route to its screen", () => {
    expect(navItemFor("/dashboard/git/pulls/42")?.title).toBe("Git")
  })

  it("returns undefined off the nav", () => {
    expect(navItemFor("/elsewhere")).toBeUndefined()
  })
})
