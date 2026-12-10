"use client"

import { KanbanBoard, KanbanCards, KanbanHeader } from "@hardness/ui/components/kanban"
import { cn } from "@hardness/ui/lib/utils"
import { ChevronsRight, Plus } from "lucide-react"
import { isOverLimit } from "../lib/stages"
import type { Project, Stage, StageId, Task } from "../types"
import { StageIcon } from "./stage-icon"
import { type CardAnswer, TaskCard } from "./task-card"

interface StageColumnProps {
  stage: Stage
  tasks: Task[]
  projects: Project[]
  onOpenTask: (id: string) => void
  onMove: (id: string, stage: StageId) => void
  onAnswer?: (id: string, answer: CardAnswer) => void
  /** Intake's "Add to Intake". */
  onAdd?: () => void
  /** Done only: fold it back into the rail. */
  onFold?: () => void
}

/** One stage: its header (icon, name, count or `n / limit`), then its cards. */
export function StageColumn({ stage, tasks, projects, onOpenTask, onMove, onAnswer, onAdd, onFold }: StageColumnProps) {
  const over = isOverLimit(tasks.length, stage.limit)
  return (
    <KanbanBoard id={stage.id} className="min-w-[150px] flex-1 gap-1.5 overflow-visible rounded-md border-0 bg-transparent">
      <KanbanHeader className="h-6 gap-1.5 border-b-0 px-1 py-0 text-xs font-semibold">
        <StageIcon stage={stage.id} />
        <span>{stage.name}</span>
        {stage.limit !== undefined ? (
          <span className={cn("font-medium text-muted-foreground", over && "font-semibold text-state-approval-text")}>
            {tasks.length} / {stage.limit}
          </span>
        ) : (
          <span className="font-medium text-muted-foreground">{tasks.length}</span>
        )}
        {onFold && (
          <button type="button" aria-label="Fold Done" onClick={onFold} className="ml-auto rounded-xs text-muted-foreground outline-none hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring">
            <ChevronsRight aria-hidden="true" className="size-3.5 rotate-180" />
          </button>
        )}
      </KanbanHeader>
      <KanbanCards className="gap-1.5 overflow-visible p-0.5">
        {tasks.map((t) => (
          <TaskCard
            key={t.id}
            task={t}
            project={projects.find((p) => p.id === t.projectId)}
            onOpen={onOpenTask}
            onMove={(to) => onMove(t.id, to)}
            onAnswer={onAnswer ? (a) => onAnswer(t.id, a) : undefined}
          />
        ))}
        {onAdd && (
          <button type="button" onClick={onAdd} className="flex items-center gap-1.5 rounded-xs p-1 text-xs text-muted-foreground outline-none hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring">
            <Plus aria-hidden="true" className="size-3" />
            Add to Intake
          </button>
        )}
      </KanbanCards>
    </KanbanBoard>
  )
}
