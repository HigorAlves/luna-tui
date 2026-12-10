import { describe, expect, it } from "vitest"
import { parseQuickCapture } from "../../quick-capture"

const NOW = new Date("2026-12-10T09:00:00")

describe("parseQuickCapture", () => {
  it("lifts every token into its field and leaves the title clean", () => {
    expect(parseQuickCapture("Notch keeps asking #hooks @luna-notch =45m !1 tomorrow", NOW)).toEqual({
      title: "Notch keeps asking",
      labels: ["hooks"],
      project: "luna-notch",
      estimateMinutes: 45,
      priority: "urgent",
      planned: "2026-12-11",
    })
  })

  it("reads hours, several labels and today", () => {
    const r = parseQuickCapture("Fix #a #b =3h today", NOW)
    expect(r).toMatchObject({ title: "Fix", labels: ["a", "b"], estimateMinutes: 180, planned: "2026-12-10" })
  })

  it("maps !0 to no priority and !4 to low", () => {
    expect(parseQuickCapture("x !0", NOW).priority).toBe("none")
    expect(parseQuickCapture("x !4", NOW).priority).toBe("low")
  })

  it("keeps a plain title untouched with no fields set", () => {
    expect(parseQuickCapture("Dark DMG background for the beta", NOW)).toEqual({
      title: "Dark DMG background for the beta",
      labels: [],
    })
  })

  it("ignores lookalikes inside words and invalid tokens", () => {
    expect(parseQuickCapture("email me@host =abc !9", NOW)).toEqual({ title: "email me@host =abc !9", labels: [] })
  })
})
