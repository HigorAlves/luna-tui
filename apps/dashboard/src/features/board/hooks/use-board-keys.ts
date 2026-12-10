"use client"

import { type RefObject, useEffect, useRef } from "react"
import type { Priority } from "../types"

/** What a key does on the board (BoardKeys.Action). */
export type BoardAction =
  | { kind: "newTask" | "quickAdd" | "start" | "openSession" | "openPullRequest" | "open" | "openSheet" | "close" | "delete" }
  | { kind: "focusUp" | "focusDown" | "focusLeft" | "focusRight" | "moveLeft" | "moveRight" | "toggleDone" | "search" }
  /** ⌘1 to ⌘9: the nth shown column, from 0. */
  | { kind: "moveToColumn"; index: number }
  | { kind: "priority"; priority: Priority }

export interface KeyInput {
  key: string
  metaKey?: boolean
  shiftKey?: boolean
  ctrlKey?: boolean
  altKey?: boolean
}

const PRIORITY_BY_DIGIT: Record<string, Priority> = { "1": "urgent", "2": "high", "3": "medium", "4": "low", "0": "none" }
const LETTERS: Record<string, BoardAction["kind"]> = {
  c: "newTask",
  n: "quickAdd",
  s: "start",
  o: "openSession",
  p: "openPullRequest",
  x: "toggleDone",
  "/": "search",
}

/**
 * The board's keyboard as one table (BoardKeys.swift). ⌃ and ⌥ combinations are never the board's. ⌘ is the Meta key.
 * Returns null for a key the board does not take.
 */
export function resolveBoardKey(e: KeyInput): BoardAction | null {
  const command = Boolean(e.metaKey)
  const shift = Boolean(e.shiftKey)
  if (e.ctrlKey || e.altKey) return null
  switch (e.key) {
    case "ArrowUp":
      return { kind: "focusUp" }
    case "ArrowDown":
      return { kind: "focusDown" }
    case "ArrowLeft":
      return { kind: command && shift ? "moveLeft" : "focusLeft" }
    case "ArrowRight":
      return { kind: command && shift ? "moveRight" : "focusRight" }
    case " ":
      return { kind: "open" }
    case "Enter":
      return { kind: command ? "openSheet" : "open" }
    case "Backspace":
    case "Delete":
      return command || shift ? null : { kind: "delete" }
    case "Escape":
      return { kind: "close" }
  }
  if (e.key.length !== 1) return null
  if (command) {
    const n = Number(e.key)
    return Number.isInteger(n) && n >= 1 && n <= 9 ? { kind: "moveToColumn", index: n - 1 } : null
  }
  const lower = e.key.toLowerCase()
  if (lower in PRIORITY_BY_DIGIT) return { kind: "priority", priority: PRIORITY_BY_DIGIT[lower] }
  const kind = LETTERS[lower]
  return kind ? ({ kind } as BoardAction) : null
}

/**
 * Where an arrow takes the focus: `grid` is the shown columns' card ids, left to right. Up and down stay in the
 * column; left and right go to the nearest column with cards, keeping the row where it can. Nothing focused
 * starts on the first card.
 */
export function stepFocus(grid: string[][], current: string | null, kind: "focusUp" | "focusDown" | "focusLeft" | "focusRight"): string | null {
  const col = grid.findIndex((ids) => current !== null && ids.includes(current))
  if (col === -1 || current === null) return grid.flat()[0] ?? null
  const row = grid[col].indexOf(current)
  if (kind === "focusUp") return grid[col][Math.max(0, row - 1)]
  if (kind === "focusDown") return grid[col][Math.min(grid[col].length - 1, row + 1)]
  const step = kind === "focusLeft" ? -1 : 1
  for (let c = col + step; c >= 0 && c < grid.length; c += step) {
    if (grid[c].length > 0) return grid[c][Math.min(row, grid[c].length - 1)]
  }
  return current
}

function isTyping(target: EventTarget | null) {
  if (!(target instanceof HTMLElement)) return false
  return Boolean(target.closest("input, textarea, select, [contenteditable]:not([contenteditable='false']), [role='textbox'], [role='combobox'], [role='searchbox']"))
}

interface UseBoardKeysOptions {
  enabled?: boolean
  /** Keys count only from inside this element or from the page body (focus nowhere). */
  scope?: RefObject<HTMLElement | null>
  /** Return false for an action it leaves to someone else; anything else claims the key. */
  onAction: (action: BoardAction, event: KeyboardEvent) => boolean | undefined | void
}

/**
 * Listens on the window, in the capture phase, so a key the board takes never reaches the kanban's own handler
 * (which would lift the card on Space and Enter). Ignored while typing.
 */
export function useBoardKeys({ enabled = true, scope, onAction }: UseBoardKeysOptions) {
  const handler = useRef(onAction)
  handler.current = onAction
  const scopeRef = useRef(scope)
  scopeRef.current = scope

  useEffect(() => {
    if (!enabled) return
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing || isTyping(e.target)) return
      const root = scopeRef.current?.current
      if (root && e.target instanceof Node && e.target !== document.body && e.target !== document.documentElement && !root.contains(e.target)) return
      const action = resolveBoardKey(e)
      if (!action) return
      if (handler.current(action, e) === false) return
      e.preventDefault()
      e.stopPropagation()
    }
    window.addEventListener("keydown", onKeyDown, true)
    return () => window.removeEventListener("keydown", onKeyDown, true)
  }, [enabled])
}
