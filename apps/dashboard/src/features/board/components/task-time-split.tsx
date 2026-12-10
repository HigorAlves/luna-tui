import { cn } from "@hardness/ui/lib/utils"
import type { TimeSplit } from "../types"

const COLOR: Record<TimeSplit["parts"][number]["kind"], string> = {
  agents: "bg-state-working",
  you: "bg-state-approval",
  waiting: "bg-state-idle",
  other: "bg-border",
}

/** Where a task's time went: a bar sized by share, with a legend (the unlabelled "other" has none). */
export function TaskTimeSplit({ split, className }: { split: TimeSplit; className?: string }) {
  return (
    <div className={cn("flex flex-col gap-2", className)}>
      <p className="flex items-baseline gap-2 text-sm">
        <b className="text-base">{split.total}</b>
        <span className="text-muted-foreground">{split.since}</span>
      </p>
      <div role="img" aria-label={`Where the time went: ${split.parts.map((p) => p.label).join(", ")}`} className="flex h-2 gap-px overflow-hidden rounded-xs">
        {split.parts.map((p) => (
          <span key={p.kind} data-kind={p.kind} className={COLOR[p.kind]} style={{ width: `${Number((p.share * 100).toFixed(1))}%` }} />
        ))}
      </div>
      <ul className="flex flex-wrap gap-x-3 gap-y-1 text-xs text-muted-foreground">
        {split.parts
          .filter((p) => p.kind !== "other")
          .map((p) => (
            <li key={p.kind} className="flex items-center gap-1">
              <span aria-hidden="true" className={cn("size-1.5 rounded-xs", COLOR[p.kind])} />
              {p.label}
            </li>
          ))}
      </ul>
    </div>
  )
}
