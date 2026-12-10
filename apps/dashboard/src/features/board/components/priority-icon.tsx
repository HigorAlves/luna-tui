import { cn } from "@hardness/ui/lib/utils"
import type { Priority } from "../types"

export const PRIORITY_LABEL: Record<Priority, string> = {
  urgent: "Urgent",
  high: "High",
  medium: "Medium",
  low: "Low",
  none: "No priority",
}

/** Canvas: Components → Priority. Urgent is a red tile with "!"; the rest are signal bars. */
export function PriorityIcon({ priority, className }: { priority: Priority; className?: string }) {
  if (priority === "urgent") {
    return (
      <span
        role="img"
        aria-label="Urgent"
        className={cn(
          "inline-flex size-3.5 shrink-0 items-center justify-center rounded-xs bg-state-p0 text-[10px] font-extrabold leading-none text-white",
          className,
        )}
      >
        !
      </span>
    )
  }
  const bars = { high: 3, medium: 2, low: 1, none: 0 }[priority]
  return (
    <svg role="img" aria-label={PRIORITY_LABEL[priority]} viewBox="0 0 14 14" className={cn("size-3.5 shrink-0", className)}>
      {[0, 1, 2].map((i) => (
        <rect
          key={i}
          x={1.5 + i * 4}
          y={9 - i * 3}
          width="3"
          height={3 + i * 3}
          rx="0.8"
          className={i < bars ? "fill-foreground/80" : "fill-foreground/20"}
        />
      ))}
    </svg>
  )
}
