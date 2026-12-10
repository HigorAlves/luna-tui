"use client"

import { KanbanBoard } from "@hardness/ui/components/kanban"
import { CheckCircle2 } from "lucide-react"
import { useCallback, useEffect, useState } from "react"

const STORAGE_KEY = "luna.board.done-open"

/**
 * Whether Done is unfolded, remembered per viewer. Folded on the server and on the first render, so the page
 * hydrates the same; the stored choice lands right after. Storage can be blocked: every access is guarded.
 */
export function useDoneOpen(): [boolean, (open: boolean) => void] {
  const [open, setOpen] = useState(false)
  useEffect(() => {
    try {
      setOpen(window.localStorage.getItem(STORAGE_KEY) === "1")
    } catch {
      // No storage: it stays folded.
    }
  }, [])
  const set = useCallback((next: boolean) => {
    setOpen(next)
    try {
      window.localStorage.setItem(STORAGE_KEY, next ? "1" : "0")
    } catch {
      // The choice holds for this visit only.
    }
  }, [])
  return [open, set]
}

/**
 * Done, folded: a 34px rail (a green check, then "Done · N" turned up). Click unfolds it. It is still Done's drop
 * target, so a card dropped on it is completed.
 */
export function DoneRail({ count, onUnfold }: { count: number; onUnfold: () => void }) {
  return (
    <KanbanBoard id="done" className="min-h-0 w-[34px] min-w-[34px] shrink-0 self-stretch rounded-lg border-0 bg-foreground/3">
      <button
        type="button"
        aria-expanded={false}
        aria-label={`Done, ${count}. Show`}
        title="Unfold Done"
        onClick={onUnfold}
        className="flex h-full w-full flex-col items-center gap-2 rounded-[inherit] pt-[22px] outline-none hover:bg-foreground/5 focus-visible:ring-2 focus-visible:ring-ring"
      >
        <CheckCircle2 aria-hidden="true" className="size-3.5 text-state-finished-text" />
        <span aria-hidden="true" className="text-[11px] font-semibold whitespace-nowrap text-muted-foreground [writing-mode:vertical-rl]">
          Done · {count}
        </span>
      </button>
    </KanbanBoard>
  )
}
