import { renderHook } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import { type BoardAction, resolveBoardKey, stepFocus, useBoardKeys } from "../../use-board-keys"

const k = (key: string, mods: { meta?: boolean; shift?: boolean; ctrl?: boolean; alt?: boolean } = {}) =>
  resolveBoardKey({ key, metaKey: mods.meta, shiftKey: mods.shift, ctrlKey: mods.ctrl, altKey: mods.alt })

describe("resolveBoardKey", () => {
  it("arrows move focus; ⌘⇧ arrows move the card", () => {
    expect(k("ArrowUp")).toEqual({ kind: "focusUp" })
    expect(k("ArrowDown")).toEqual({ kind: "focusDown" })
    expect(k("ArrowLeft")).toEqual({ kind: "focusLeft" })
    expect(k("ArrowRight")).toEqual({ kind: "focusRight" })
    expect(k("ArrowLeft", { meta: true, shift: true })).toEqual({ kind: "moveLeft" })
    expect(k("ArrowRight", { meta: true, shift: true })).toEqual({ kind: "moveRight" })
    expect(k("ArrowRight", { meta: true })).toEqual({ kind: "focusRight" })
  })

  it("space and return open, ⌘↩ opens the full page, esc closes", () => {
    expect(k(" ")).toEqual({ kind: "open" })
    expect(k("Enter")).toEqual({ kind: "open" })
    expect(k("Enter", { meta: true })).toEqual({ kind: "openSheet" })
    expect(k("Escape")).toEqual({ kind: "close" })
  })

  it("backspace deletes, but not with ⌘ or ⇧", () => {
    expect(k("Backspace")).toEqual({ kind: "delete" })
    expect(k("Delete")).toEqual({ kind: "delete" })
    expect(k("Backspace", { meta: true })).toBeNull()
    expect(k("Backspace", { shift: true })).toBeNull()
  })

  it("letters, case-insensitively", () => {
    expect(k("c")).toEqual({ kind: "newTask" })
    expect(k("n")).toEqual({ kind: "quickAdd" })
    expect(k("S")).toEqual({ kind: "start" })
    expect(k("o")).toEqual({ kind: "openSession" })
    expect(k("p")).toEqual({ kind: "openPullRequest" })
    expect(k("x")).toEqual({ kind: "toggleDone" })
    expect(k("/")).toEqual({ kind: "search" })
    expect(k("z")).toBeNull()
  })

  it("digits set the priority: 1 Urgent, 2 High, 3 Medium, 4 Low, 0 none", () => {
    expect(k("1")).toEqual({ kind: "priority", priority: "urgent" })
    expect(k("2")).toEqual({ kind: "priority", priority: "high" })
    expect(k("3")).toEqual({ kind: "priority", priority: "medium" })
    expect(k("4")).toEqual({ kind: "priority", priority: "low" })
    expect(k("0")).toEqual({ kind: "priority", priority: "none" })
    expect(k("5")).toBeNull()
  })

  it("⌘1 to ⌘9 move to the nth shown column (zero-based)", () => {
    expect(k("1", { meta: true })).toEqual({ kind: "moveToColumn", index: 0 })
    expect(k("9", { meta: true })).toEqual({ kind: "moveToColumn", index: 8 })
    expect(k("0", { meta: true })).toBeNull()
  })

  it("never takes ctrl or option combinations", () => {
    expect(k("s", { ctrl: true })).toBeNull()
    expect(k("s", { alt: true })).toBeNull()
    expect(k("ArrowUp", { ctrl: true })).toBeNull()
  })

  it("leaves ⌘ plus a letter to the browser", () => {
    expect(k("s", { meta: true })).toBeNull()
  })
})

describe("stepFocus", () => {
  const grid = [["a", "b", "c"], [], ["d", "e"]]

  it("starts on the first card when nothing is focused", () => {
    expect(stepFocus(grid, null, "focusDown")).toBe("a")
    expect(stepFocus(grid, "gone", "focusRight")).toBe("a")
  })

  it("moves within a column and stops at its ends", () => {
    expect(stepFocus(grid, "a", "focusDown")).toBe("b")
    expect(stepFocus(grid, "c", "focusDown")).toBe("c")
    expect(stepFocus(grid, "a", "focusUp")).toBe("a")
  })

  it("crosses columns, skipping empty ones, keeping the row where it can", () => {
    expect(stepFocus(grid, "b", "focusRight")).toBe("e")
    expect(stepFocus(grid, "c", "focusRight")).toBe("e")
    expect(stepFocus(grid, "e", "focusLeft")).toBe("b")
    expect(stepFocus(grid, "a", "focusLeft")).toBe("a")
  })
})

describe("useBoardKeys", () => {
  const press = (init: KeyboardEventInit, target: EventTarget = document.body) => {
    const event = new KeyboardEvent("keydown", { bubbles: true, cancelable: true, ...init })
    target.dispatchEvent(event)
    return event
  }

  it("hands a resolved key to onAction and claims it", () => {
    const onAction = vi.fn<(a: BoardAction) => boolean>(() => true)
    renderHook(() => useBoardKeys({ onAction }))
    const event = press({ key: "s" })
    expect(onAction).toHaveBeenCalledWith({ kind: "start" }, expect.anything())
    expect(event.defaultPrevented).toBe(true)
  })

  it("lets a key through when onAction does not handle it", () => {
    renderHook(() => useBoardKeys({ onAction: () => false }))
    expect(press({ key: "c" }).defaultPrevented).toBe(false)
  })

  it("is ignored while typing", () => {
    const onAction = vi.fn(() => true)
    renderHook(() => useBoardKeys({ onAction }))
    const input = document.createElement("input")
    document.body.append(input)
    press({ key: "s" }, input)
    input.remove()
    expect(onAction).not.toHaveBeenCalled()
  })

  it("does nothing when disabled", () => {
    const onAction = vi.fn(() => true)
    renderHook(() => useBoardKeys({ onAction, enabled: false }))
    press({ key: "s" })
    expect(onAction).not.toHaveBeenCalled()
  })

  it("with a scope, ignores keys from elsewhere on the page", () => {
    const onAction = vi.fn(() => true)
    const scope = document.createElement("div")
    const inside = document.createElement("button")
    const outside = document.createElement("button")
    scope.append(inside)
    document.body.append(scope, outside)
    renderHook(() => useBoardKeys({ onAction, scope: { current: scope } }))
    press({ key: "s" }, outside)
    expect(onAction).not.toHaveBeenCalled()
    press({ key: "s" }, inside)
    press({ key: "s" }, document.body)
    expect(onAction).toHaveBeenCalledTimes(2)
    scope.remove()
    outside.remove()
  })
})
