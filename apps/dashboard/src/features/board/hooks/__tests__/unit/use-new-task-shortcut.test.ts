import { renderHook } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { afterEach, describe, expect, it, vi } from "vitest"
import { useNewTaskShortcut } from "../../use-new-task-shortcut"

afterEach(() => {
  document.body.innerHTML = ""
})

describe("useNewTaskShortcut", () => {
  it("opens on c", async () => {
    const onOpen = vi.fn()
    renderHook(() => useNewTaskShortcut(onOpen))
    await userEvent.keyboard("c")
    expect(onOpen).toHaveBeenCalledTimes(1)
  })

  it("opens on Cmd+N and Ctrl+N, and stops the browser's new window", async () => {
    const onOpen = vi.fn()
    renderHook(() => useNewTaskShortcut(onOpen))
    const cmd = new KeyboardEvent("keydown", { key: "n", metaKey: true, cancelable: true, bubbles: true })
    document.dispatchEvent(cmd)
    document.dispatchEvent(new KeyboardEvent("keydown", { key: "n", ctrlKey: true, bubbles: true }))
    expect(onOpen).toHaveBeenCalledTimes(2)
    expect(cmd.defaultPrevented).toBe(true)
  })

  it("ignores typing in an input, a textarea and contenteditable", async () => {
    const onOpen = vi.fn()
    renderHook(() => useNewTaskShortcut(onOpen))
    document.body.innerHTML = `<input aria-label="i" /><textarea aria-label="t"></textarea><div contenteditable="true" tabindex="0" aria-label="e"></div>`
    for (const label of ["i", "t", "e"]) {
      const el = document.querySelector<HTMLElement>(`[aria-label="${label}"]`)
      el?.focus()
      el?.dispatchEvent(new KeyboardEvent("keydown", { key: "c", bubbles: true }))
      el?.dispatchEvent(new KeyboardEvent("keydown", { key: "n", metaKey: true, bubbles: true }))
    }
    expect(onOpen).not.toHaveBeenCalled()
  })

  it("ignores c with a modifier, such as Cmd+C to copy", () => {
    const onOpen = vi.fn()
    renderHook(() => useNewTaskShortcut(onOpen))
    document.dispatchEvent(new KeyboardEvent("keydown", { key: "c", metaKey: true, bubbles: true }))
    document.dispatchEvent(new KeyboardEvent("keydown", { key: "c", ctrlKey: true, bubbles: true }))
    expect(onOpen).not.toHaveBeenCalled()
  })

  it("does nothing when disabled", async () => {
    const onOpen = vi.fn()
    renderHook(() => useNewTaskShortcut(onOpen, { enabled: false }))
    await userEvent.keyboard("c")
    expect(onOpen).not.toHaveBeenCalled()
  })
})
