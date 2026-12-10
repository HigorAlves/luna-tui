"use client"

import { Button } from "@hardness/ui/components/button"
import { Checkbox } from "@hardness/ui/components/checkbox"
import { cn } from "@hardness/ui/lib/utils"
import { useState } from "react"
import type { Criterion } from "../types"

export const DONE_BOX = "data-checked:border-state-finished data-checked:bg-state-finished data-checked:text-white"

/** The acceptance criteria. Ticking one changes this component's state only: the service has no method for it yet. */
export function TaskCriteria({ criteria, suggest = false }: { criteria: Criterion[]; suggest?: boolean }) {
  const [items, setItems] = useState(criteria)
  const [asked, setAsked] = useState(false)
  const done = items.filter((c) => c.done).length

  return (
    <section aria-labelledby="task-criteria-h" className="flex flex-col gap-2">
      <div className="flex items-center gap-2">
        <h3 id="task-criteria-h" className="text-xs font-semibold">
          Acceptance criteria
        </h3>
        {items.length > 0 && <span className="text-xs text-muted-foreground">{done} of {items.length}</span>}
        <span className="flex-1" />
        {suggest && (
          <Button size="xs" variant="ghost" type="button" className="text-link" onClick={() => setAsked(true)}>
            Suggest more
          </Button>
        )}
      </div>
      {items.length === 0 ? (
        <p className="text-xs text-muted-foreground">No criteria yet</p>
      ) : (
        <ul className="flex flex-col gap-1.5">
          {items.map((c) => (
            <li key={c.id} className="flex items-center gap-2 text-sm">
              <Checkbox
                aria-label={c.text}
                checked={c.done}
                className={DONE_BOX}
                onCheckedChange={(checked) => setItems((all) => all.map((x) => (x.id === c.id ? { ...x, done: checked } : x)))}
              />
              <span aria-hidden="true" className="min-w-0 flex-1">
                {c.text}
              </span>
              {c.note && <span className="shrink-0 text-xs text-state-finished-text">{c.note}</span>}
            </li>
          ))}
        </ul>
      )}
      {asked && <p className="text-xs text-muted-foreground">Asked the agent for more criteria.</p>}
    </section>
  )
}
