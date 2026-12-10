"use client"

import { Button } from "@hardness/ui/components/button"
import { Checkbox } from "@hardness/ui/components/checkbox"
import { X } from "lucide-react"
import { useState } from "react"
import type { Criterion } from "../types"
import { TaskAddRow } from "./task-add-row"

export const DONE_BOX = "data-checked:border-state-finished data-checked:bg-state-finished data-checked:text-white"

/**
 * Acceptance criteria: green checkboxes, met ones not struck, a remove on hover, "Add a criterion". With none, a
 * button writes them from the description (off while there is none). Changes live in this component only: the
 * service has no method for them yet.
 */
export function TaskCriteria({ criteria, description }: { criteria: Criterion[]; description?: string }) {
  const [items, setItems] = useState(criteria)
  const [asked, setAsked] = useState<string | null>(null)
  const done = items.filter((c) => c.done).length

  return (
    <section aria-labelledby="task-criteria-h" className="flex flex-col gap-2">
      <div className="flex items-center gap-2">
        <h3 id="task-criteria-h" className="text-xs font-semibold">
          Acceptance criteria
        </h3>
        {items.length > 0 && (
          <span className="text-xs text-muted-foreground">
            {done} of {items.length}
          </span>
        )}
        <span className="flex-1" />
        {items.length > 0 && (
          <Button size="xs" variant="ghost" type="button" className="text-link" onClick={() => setAsked("Asked the agent for more criteria.")}>
            Suggest more
          </Button>
        )}
      </div>
      {items.length === 0 ? (
        <Button
          size="xs"
          variant="secondary"
          type="button"
          className="self-start"
          disabled={!description?.trim()}
          onClick={() => setAsked("Asked the agent to write them from the description.")}
        >
          Write them from the description
        </Button>
      ) : (
        <ul className="flex flex-col gap-1.5">
          {items.map((c) => (
            <li key={c.id} className="group/criterion flex items-center gap-2 text-sm">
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
              <button
                type="button"
                aria-label={`Remove: ${c.text}`}
                onClick={() => setItems((all) => all.filter((x) => x.id !== c.id))}
                className="shrink-0 rounded-sm p-0.5 text-muted-foreground opacity-0 outline-none hover:text-foreground focus-visible:opacity-100 focus-visible:ring-2 focus-visible:ring-ring/50 group-hover/criterion:opacity-100"
              >
                <X aria-hidden="true" className="size-3" />
              </button>
            </li>
          ))}
        </ul>
      )}
      <TaskAddRow label="Add a criterion" onAdd={(text) => setItems((all) => [...all, { id: `local-${all.length + 1}`, text, done: false }])} />
      {asked && (
        <p role="status" className="text-xs text-muted-foreground">
          {asked}
        </p>
      )}
    </section>
  )
}
