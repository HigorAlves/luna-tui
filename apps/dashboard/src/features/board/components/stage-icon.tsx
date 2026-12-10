import { cn } from "@hardness/ui/lib/utils"
import { BadgeCheck, Camera, CheckCircle2, Hammer, Inbox, ListChecks, ListFilter, type LucideIcon, Package } from "lucide-react"
import type { StageId } from "../types"

const ICONS: Record<StageId, LucideIcon> = {
  intake: Inbox,
  triage: ListFilter,
  approved: BadgeCheck,
  build: Hammer,
  verify: ListChecks,
  evidence: Camera,
  ship: Package,
  done: CheckCircle2,
}

export function StageIcon({ stage, className }: { stage: StageId; className?: string }) {
  const Icon = ICONS[stage]
  return <Icon aria-hidden="true" className={cn("size-3.5 shrink-0", stage === "done" && "text-state-finished-text", className)} />
}
