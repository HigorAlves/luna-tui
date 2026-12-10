"use client"

import { useEffect, useRef } from "react"

function isTyping(target: EventTarget | null) {
  if (!(target instanceof HTMLElement)) return false
  return Boolean(target.closest("input, textarea, select, [contenteditable]:not([contenteditable='false'])"))
}

/** Opens New task on `c`, or on ⌘N / Ctrl+N, unless focus is in a field. Pass `enabled: false` while a sheet is open. */
export function useNewTaskShortcut(onOpen: () => void, { enabled = true }: { enabled?: boolean } = {}) {
  const open = useRef(onOpen)
  open.current = onOpen

  useEffect(() => {
    if (!enabled) return
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || isTyping(e.target)) return
      const key = e.key.toLowerCase()
      if (key === "n" && (e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey) {
        e.preventDefault()
        open.current()
      } else if (key === "c" && !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey) {
        e.preventDefault()
        open.current()
      }
    }
    document.addEventListener("keydown", onKeyDown)
    return () => document.removeEventListener("keydown", onKeyDown)
  }, [enabled])
}
