"use client"

import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from "@hardness/ui/components/dropdown-menu"
import { Check, Trash2, X } from "lucide-react"
import { STAGES } from "../lib/stages"
import type { StageId } from "../types"

interface BulkBarProps {
  count: number
  onComplete: () => void
  /** Each card goes through the gate; the ones it refuses stay. */
  onMove: (stage: StageId) => void
  onDelete: () => void
  onClear: () => void
}

const BUTTON =
  "inline-flex h-6 items-center gap-1 rounded-full px-2.5 text-xs font-medium outline-none hover:bg-foreground/10 focus-visible:ring-2 focus-visible:ring-ring aria-expanded:bg-foreground/10"

/** The capsule at the bottom while cards are selected: "N selected", Complete, Move to, Delete, ×. */
export function BulkBar({ count, onComplete, onMove, onDelete, onClear }: BulkBarProps) {
  if (count === 0) return null
  return (
    <div
      role="toolbar"
      aria-label="Selected tasks"
      className="fixed bottom-6 left-1/2 z-40 flex -translate-x-1/2 items-center gap-1 rounded-full border bg-popover/95 p-1 pl-3 text-popover-foreground shadow-lg backdrop-blur-sm"
    >
      <span className="pr-1 text-xs font-semibold" aria-live="polite">
        {count} selected
      </span>
      <button type="button" className={BUTTON} onClick={onComplete}>
        <Check aria-hidden="true" className="size-3" />
        Complete
      </button>
      <DropdownMenu>
        <DropdownMenuTrigger className={BUTTON}>Move to</DropdownMenuTrigger>
        <DropdownMenuContent side="top" className="w-auto min-w-36">
          {STAGES.map((s) => (
            <DropdownMenuItem key={s.id} onSelect={() => onMove(s.id)}>
              {s.name}
            </DropdownMenuItem>
          ))}
        </DropdownMenuContent>
      </DropdownMenu>
      <button type="button" className={`${BUTTON} text-state-error-text`} onClick={onDelete}>
        <Trash2 aria-hidden="true" className="size-3" />
        Delete
      </button>
      <button type="button" aria-label="Clear selection" className={`${BUTTON} w-6 justify-center px-0`} onClick={onClear}>
        <X aria-hidden="true" className="size-3" />
      </button>
    </div>
  )
}
