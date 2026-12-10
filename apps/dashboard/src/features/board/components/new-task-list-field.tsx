"use client"

import { Button } from "@hardness/ui/components/button"
import { PlusIcon, XIcon } from "lucide-react"
import { useEffect, useRef, useState } from "react"

/** A list of one-line texts for New task (criteria, subtasks): rows you type into, and an add button. */
export function NewTaskListField({
  heading,
  addLabel,
  itemLabel,
  items,
  onChange,
  action,
}: {
  heading: string
  addLabel: string
  /** Names each row's input, e.g. "Criterion". */
  itemLabel: string
  items: string[]
  onChange: (items: string[]) => void
  /** Sits at the heading's right, e.g. the description writer. */
  action?: React.ReactNode
}) {
  const [focusLast, setFocusLast] = useState(false)
  const last = useRef<HTMLInputElement>(null)
  useEffect(() => {
    if (focusLast) {
      last.current?.focus()
      setFocusLast(false)
    }
  }, [focusLast])

  const count = items.filter((t) => t.trim()).length
  return (
    <section aria-label={heading} className="flex flex-col gap-1.5">
      <div className="flex items-center gap-2">
        <h3 className="text-sm font-medium">{heading}</h3>
        {count > 0 && <span className="text-xs text-muted-foreground">{count}</span>}
        <span className="flex-1" />
        {action}
      </div>
      <ul className="flex flex-col gap-0.5">
        {items.map((text, i) => (
          // biome-ignore lint/suspicious/noArrayIndexKey: rows are edited in place
          <li key={i} className="group flex items-center gap-2">
            <span aria-hidden="true" className="size-4 shrink-0 rounded-xs border border-input" />
            <input
              ref={i === items.length - 1 ? last : undefined}
              aria-label={`${itemLabel} ${i + 1}`}
              value={text}
              onChange={(e) => onChange(items.map((t, j) => (j === i ? e.target.value : t)))}
              onKeyDown={(e) => {
                if (e.key === "Enter" && !(e.metaKey || e.ctrlKey) && text.trim()) {
                  e.preventDefault()
                  onChange([...items, ""])
                  setFocusLast(true)
                }
                if (e.key === "Backspace" && text === "") {
                  e.preventDefault()
                  onChange(items.filter((_, j) => j !== i))
                }
              }}
              className="h-7 min-w-0 flex-1 rounded-xs bg-transparent text-sm outline-none focus-visible:ring-2 focus-visible:ring-ring/50"
            />
            <button
              type="button"
              aria-label={`Remove ${itemLabel.toLowerCase()} ${i + 1}`}
              onClick={() => onChange(items.filter((_, j) => j !== i))}
              className="rounded-xs p-0.5 text-muted-foreground opacity-0 outline-none hover:text-foreground focus-visible:opacity-100 focus-visible:ring-2 focus-visible:ring-ring/50 group-hover:opacity-100"
            >
              <XIcon aria-hidden="true" className="size-3.5" />
            </button>
          </li>
        ))}
      </ul>
      <Button
        variant="ghost"
        size="sm"
        className="w-fit text-link"
        onClick={() => {
          onChange([...items, ""])
          setFocusLast(true)
        }}
      >
        <PlusIcon aria-hidden="true" />
        {addLabel}
      </Button>
    </section>
  )
}
