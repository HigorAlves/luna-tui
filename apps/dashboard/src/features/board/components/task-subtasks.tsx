"use client"

import { Checkbox } from "@hardness/ui/components/checkbox"
import { cn } from "@hardness/ui/lib/utils"
import { useState } from "react"
import type { Subtask } from "../types"
import { TaskAddRow } from "./task-add-row"
import { DONE_BOX } from "./task-criteria"

/** Subtasks, "d of N", an optional meter (the full page) and "Add a subtask". Changes live here only: the service has no method for them yet. */
export function TaskSubtasks({ subtasks, meter = false }: { subtasks: Subtask[]; meter?: boolean }) {
  const [items, setItems] = useState(subtasks)
  const done = items.filter((s) => s.done).length

  return (
    <section aria-labelledby="task-subtasks-h" className="flex flex-col gap-2">
      <div className="flex items-center gap-2">
        <h3 id="task-subtasks-h" className="text-xs font-semibold">
          Subtasks
        </h3>
        {items.length > 0 && (
          <span className="text-xs text-muted-foreground">
            {done} of {items.length}
          </span>
        )}
        {meter && items.length > 0 && (
          <span aria-hidden="true" data-testid="subtasks-meter" className="h-1 w-20 overflow-hidden rounded-full bg-muted">
            <span className="block h-full rounded-full bg-state-finished" style={{ width: `${(done / items.length) * 100}%` }} />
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
      <TaskAddRow label="Add a subtask" onAdd={(text) => setItems((all) => [...all, { id: `local-${all.length + 1}`, text, done: false }])} />
    </section>
  )
}
