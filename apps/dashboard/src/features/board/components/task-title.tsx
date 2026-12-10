"use client"

import { useState } from "react"
import { cn } from "@hardness/ui/lib/utils"

/** A title you click to edit: Enter or leaving the field keeps it, Esc cancels. Kept here only (the service has no rename yet). */
export function TaskTitle({ title, className }: { title: string; className?: string }) {
  const [value, setValue] = useState(title)
  const [editing, setEditing] = useState(false)
  const [draft, setDraft] = useState(title)
  const keep = () => {
    setValue(draft.trim() || value)
    setEditing(false)
  }

  return editing ? (
    <input
      aria-label="Title"
      // biome-ignore lint/a11y/noAutofocus: the user just asked to edit it
      autoFocus
      value={draft}
      onChange={(e) => setDraft(e.target.value)}
      onBlur={keep}
      onKeyDown={(e) => {
        if (e.key === "Enter") keep()
        if (e.key === "Escape") {
          e.stopPropagation()
          setEditing(false)
        }
      }}
      className={cn("w-full rounded-sm bg-card px-1 outline-none ring-2 ring-ring/50", className)}
    />
  ) : (
    <button
      type="button"
      onClick={() => {
        setDraft(value)
        setEditing(true)
      }}
      className={cn("w-full rounded-sm text-start outline-none focus-visible:ring-2 focus-visible:ring-ring/50", className)}
    >
      {value}
    </button>
  )
}
