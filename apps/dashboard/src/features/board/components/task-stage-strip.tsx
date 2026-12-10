import { cn } from "@hardness/ui/lib/utils"
import { STAGES } from "../lib/stages"
import type { StageId, Task } from "../types"

/** All eight stages across the page, each with how long the task spent there. */
export function TaskStageStrip({ task }: { task: Task }) {
  const byStage = new Map(task.timeline.map((t) => [t.stage, t]))
  const currentIdx = STAGES.findIndex((s) => s.id === task.stage)
  const status = (id: StageId, idx: number) => byStage.get(id)?.status ?? (idx < currentIdx ? "past" : idx === currentIdx ? "now" : "next")
  return (
    <ol aria-label="Stages" className="flex gap-1 overflow-x-auto">
      {STAGES.map((s, idx) => {
        const st = status(s.id, idx)
        return (
          <li
            key={s.id}
            data-status={st}
            aria-current={st === "now" ? "step" : undefined}
            className={cn(
              "flex min-w-[4.5rem] flex-1 flex-col rounded-sm px-2 py-1 text-xs",
              st === "past" && "bg-state-finished/15 text-state-finished-text",
              st === "now" && "bg-state-working/15 text-state-working-text ring-1 ring-state-working",
              st === "next" && "bg-muted text-muted-foreground",
            )}
          >
            <span className="font-semibold">{s.name}</span>
            <span className="h-4 truncate">{byStage.get(s.id)?.duration ?? " "}</span>
          </li>
        )
      })}
    </ol>
  )
}
