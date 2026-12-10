"use client"

import { Button } from "@hardness/ui/components/button"
import { Checkbox } from "@hardness/ui/components/checkbox"
import { cn } from "@hardness/ui/lib/utils"
import { Plus } from "lucide-react"
import { useState } from "react"
import type { Subtask } from "../types"
import { DONE_BOX } from "./task-criteria"

/** Subtasks. Ticking and adding change this component's state only: the service has no method for them yet. */
export function TaskSubtasks({ subtasks, allowAdd = false }: { subtasks: Subtask[]; allowAdd?: boolean }) {
  const [items, setItems] = useState(subtasks)
  const [adding, setAdding] = useState(false)
  const [draft, setDraft] = useState("")
  const done = items.filter((s) => s.done).length

  const add = () => {
    const text = draft.trim()
    if (text) setItems((all) => [...all, { id: `local-${all.length + 1}`, text, done: false }])
    setDraft("")
    setAdding(false)
  }

  if (items.length === 0 && !allowAdd) return null

  return (
    <section aria-labelledby="task-subtasks-h" className="flex flex-col gap-2">
      <div className="flex items-center gap-2">
        <h3 id="task-subtasks-h" className="text-xs font-semibold">
          Subtasks
        </h3>
        {items.length > 0 && <span className="text-xs text-muted-foreground">{done} of {items.length}</span>}
        {items.length > 0 && (
          <span aria-hidden="true" className="h-1 w-20 overflow-hidden rounded-full bg-muted">
            <span className="block h-full rounded-full bg-primary" style={{ width: `${(done / items.length) * 100}%` }} />
          </span>
        )}
      </div>
      <ul className="flex flex-col gap-1.5">
        {items.map((s) => (
          <li key={s.id} className={cn("flex items-center gap-2 text-sm", s.done && "text-muted-foreground")}>
            <Checkbox
              aria-label={s.text}
              checked={s.done}
              className={DONE_BOX}
              onCheckedChange={(checked) => setItems((all) => all.map((x) => (x.id === s.id ? { ...x, done: checked } : x)))}
            />
            <span aria-hidden="true" className={s.done ? "line-through" : undefined}>
              {s.text}
            </span>
          </li>
        ))}
      </ul>
      {allowAdd &&
        (adding ? (
          <input
            aria-label="New subtask"
            // biome-ignore lint/a11y/noAutofocus: the user just asked to add one
            autoFocus
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            onBlur={add}
            onKeyDown={(e) => {
              if (e.key === "Enter") add()
              if (e.key === "Escape") {
                setDraft("")
                setAdding(false)
              }
            }}
            className="h-7 rounded-sm border bg-card px-2 text-sm outline-none focus-visible:ring-2 focus-visible:ring-ring/50"
          />
        ) : (
          <Button size="xs" variant="ghost" type="button" className="self-start text-muted-foreground" onClick={() => setAdding(true)}>
            <Plus aria-hidden="true" /> Add a subtask
          </Button>
        ))}
    </section>
  )
}
