"use client"

import { CheckCircle2 } from "lucide-react"

/** Done, folded: a thin rail with the count, unfolding on click (canvas: the Done rail). */
export function DoneRail({ count, onUnfold }: { count: number; onUnfold: () => void }) {
  return (
    <button
      type="button"
      aria-expanded={false}
      aria-label={`Done, ${count}. Show`}
      onClick={onUnfold}
      className="flex w-[34px] shrink-0 flex-col items-center gap-2 self-stretch rounded-md bg-muted/60 pt-3 outline-none hover:bg-muted focus-visible:ring-2 focus-visible:ring-ring"
    >
      <CheckCircle2 aria-hidden="true" className="size-3.5 text-state-finished-text" />
      <span className="text-xs font-semibold text-muted-foreground [writing-mode:vertical-rl]">Done · {count}</span>
    </button>
  )
}
