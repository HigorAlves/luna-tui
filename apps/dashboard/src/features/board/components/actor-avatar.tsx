import { cn } from "@hardness/ui/lib/utils"
import type { Actor } from "../types"

/** You in the accent, agents in clay; initials only. */
export function ActorAvatar({ actor, className }: { actor: Actor; className?: string }) {
  return (
    <span
      title={actor.name}
      className={cn(
        "inline-flex size-4 shrink-0 items-center justify-center rounded-full text-[7.5px] font-bold text-white",
        actor.kind === "you" ? "bg-primary" : "bg-[#D97757]",
        className,
      )}
    >
      {actor.initials}
    </span>
  )
}
