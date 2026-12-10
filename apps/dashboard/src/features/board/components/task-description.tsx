"use client"

import { Textarea } from "@hardness/ui/components/textarea"
import { cn } from "@hardness/ui/lib/utils"
import { useState } from "react"

/** The description: read as text, three lines in the inspector; a click edits it (Esc cancels, leaving the field saves). Kept here only. */
export function TaskDescription({ text, clamp = false }: { text?: string; clamp?: boolean }) {
  const [value, setValue] = useState(text ?? "")
  const [editing, setEditing] = useState(false)
  const [draft, setDraft] = useState(value)

  return (
    <section aria-labelledby="task-description-h" className="flex flex-col gap-1">
      <h3 id="task-description-h" className="text-xs font-semibold">
        Description
      </h3>
      {editing ? (
        <Textarea
          aria-label="Description"
          // biome-ignore lint/a11y/noAutofocus: the user just asked to edit it
          autoFocus
          rows={4}
          value={draft}
          onChange={(e) => setDraft(e.target.value)}
          onBlur={() => {
            setValue(draft)
            setEditing(false)
          }}
          onKeyDown={(e) => {
            if (e.key === "Escape") {
              e.stopPropagation()
              setDraft(value)
              setEditing(false)
            }
          }}
          className="text-sm"
        />
      ) : (
        <button
          type="button"
          aria-label={value ? `Edit the description: ${value}` : "Add a description"}
          onClick={() => {
            setDraft(value)
            setEditing(true)
          }}
          className="rounded-sm text-start text-sm outline-none focus-visible:ring-2 focus-visible:ring-ring/50"
        >
          {value ? (
            <span className={cn("block whitespace-pre-wrap text-muted-foreground", clamp && "line-clamp-3")}>{value}</span>
          ) : (
            <span className="text-xs text-muted-foreground">Add a description</span>
          )}
        </button>
      )}
    </section>
  )
}
