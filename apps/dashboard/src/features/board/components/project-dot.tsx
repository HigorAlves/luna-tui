import { cn } from "@hardness/ui/lib/utils"

/** A project's colour dot. The colour is data (each project has its own), so it is the one inline style. */
export function ProjectDot({ color, className }: { color: string; className?: string }) {
  return <span aria-hidden="true" className={cn("size-1.5 shrink-0 rounded-full", className)} style={{ backgroundColor: color }} />
}
