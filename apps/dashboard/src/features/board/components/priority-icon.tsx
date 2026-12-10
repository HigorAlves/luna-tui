import { cn } from "@hardness/ui/lib/utils"
import type { Priority } from "../types"

export const PRIORITY_LABEL: Record<Priority, string> = {
  urgent: "Urgent",
  high: "High",
  medium: "Medium",
  low: "Low",
  none: "No priority",
}

/**
 * The notch's PriorityGlyph: no priority is a dash, low to high are signal bars (1, 2, 3 of 3 lit), urgent is a
 * filled exclamation square in the error colour.
 */
export function PriorityIcon({ priority, className }: { priority: Priority; className?: string }) {
  const label = PRIORITY_LABEL[priority]
  if (priority === "urgent") {
    return (
      <svg role="img" aria-label={label} data-priority="urgent" viewBox="0 0 14 14" className={cn("size-3.5 shrink-0", className)}>
        <rect x="1.5" y="1.5" width="11" height="11" rx="2.5" className="fill-state-error" />
        <rect x="6.2" y="3.8" width="1.6" height="4.2" rx="0.8" className="fill-white" />
        <circle cx="7" cy="9.9" r="1" className="fill-white" />
      </svg>
    )
  }
  if (priority === "none") {
    return (
      <svg role="img" aria-label={label} data-priority="none" viewBox="0 0 14 14" className={cn("size-3.5 shrink-0", className)}>
        <rect x="3" y="6.4" width="8" height="1.4" rx="0.7" className="fill-muted-foreground/60" />
      </svg>
    )
  }
  const bars = { high: 3, medium: 2, low: 1 }[priority]
  return (
    <svg role="img" aria-label={label} data-priority={priority} viewBox="0 0 14 14" className={cn("size-3.5 shrink-0", className)}>
      {[0, 1, 2].map((i) => (
        <rect
          key={i}
          x={1.5 + i * 4}
          y={9 - i * 3}
          width="3"
          height={3 + i * 3}
          rx="0.8"
          className={i < bars ? "fill-foreground/75" : "fill-foreground/20"}
        />
      ))}
    </svg>
  )
}
