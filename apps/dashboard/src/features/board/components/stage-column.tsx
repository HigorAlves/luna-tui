"use client"

import { KanbanBoard, KanbanCards, KanbanHeader } from "@hardness/ui/components/kanban"
import { cn } from "@hardness/ui/lib/utils"
import { ChevronsLeft, Lock } from "lucide-react"
import type { MouseEvent } from "react"
import type { DisplaySettings } from "../lib/display"
import { isOverLimit } from "../lib/stages"
import type { Project, Stage, Task } from "../types"
import { CardContextMenu } from "./card-context-menu"
import { QuickAdd } from "./quick-add"
import { StageIcon } from "./stage-icon"
import { type CardActions, TaskCard } from "./task-card"

export interface ColumnHint {
  text: string
  /** False when the drop would be refused. */
  ok: boolean
}

interface StageColumnProps {
  /** The column's id: the stage's, or the group's under another grouping. */
  id: string
  title: string
  /** Set when the column is a stage (Group by Stage). */
  stage?: Stage
  tasks: Task[]
  projects: Project[]
  display: DisplaySettings
  actions: CardActions
  /** Another grouping than Stage: no drops, no quick add. */
  readOnly?: boolean
  /** While a card is held over the column: what dropping it would do. */
  hint?: ColumnHint | null
  /** The filtered project skips this stage. */
  skippedFor?: string
  openTaskId?: string | null
  selected?: ReadonlySet<string>
  focusedId?: string | null
  onPressCard: (task: Task, e: MouseEvent) => void
  onFocusCard?: (task: Task) => void
  /** Intake only. */
  quickAdd?: { defaultProjectId: string | null; open: boolean; onOpenChange: (open: boolean) => void; onOpenSheet: () => void }
  /** Done only: fold it back into the rail. */
  onFold?: () => void
}

/** One column: its header (icon, name, count or `n / limit`, or the drag hint), then its cards. */
export function StageColumn({
  id,
  title,
  stage,
  tasks,
  projects,
  display,
  actions,
  readOnly,
  hint,
  skippedFor,
  openTaskId,
  selected,
  focusedId,
  onPressCard,
  onFocusCard,
  quickAdd,
  onFold,
}: StageColumnProps) {
  const limit = stage?.limit
  const over = isOverLimit(tasks.length, limit)
  return (
    <KanbanBoard id={id} className="min-h-0 min-w-[150px] flex-1 basis-0 gap-1.5 overflow-visible rounded-lg border-0 bg-transparent data-over:ring-0">
      <KanbanHeader className="h-6 min-h-6 gap-1.5 border-b-0 px-1 py-0 text-[11.5px]">
        {stage && <StageIcon stage={stage.id} />}
        {hint ? (
          <span data-slot="stage-hint" data-refused={hint.ok ? undefined : ""} className="truncate font-semibold text-primary">
            {hint.text}
          </span>
        ) : (
          <>
            <span className="truncate font-semibold">{title}</span>
            {limit !== undefined ? (
              <span
                title={`Limit ${limit}: past it the count turns amber, nothing is refused`}
                className={cn("font-medium text-muted-foreground", over && "text-state-approval-text")}
              >
                {tasks.length} / {limit}
              </span>
            ) : (
              <span className="font-medium text-muted-foreground">{tasks.length}</span>
            )}
            {stage?.id === "approved" && !readOnly && (
              <span role="img" aria-label="Only Approve moves a card here" title="Only Approve moves a card here" className="text-muted-foreground">
                <Lock aria-hidden="true" className="size-3" />
              </span>
            )}
            {skippedFor && <span className="truncate text-[10px] font-normal text-muted-foreground">Skipped for {skippedFor}</span>}
          </>
        )}
        {onFold && (
          <button
            type="button"
            aria-label="Fold Done to a rail"
            title="Fold Done to a rail"
            onClick={onFold}
            className="ml-auto shrink-0 rounded-xs text-muted-foreground outline-none hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring"
          >
            <ChevronsLeft aria-hidden="true" className="size-3.5" />
          </button>
        )}
      </KanbanHeader>
      <KanbanCards className={cn("gap-1.5 overflow-x-hidden p-1", hint && "rounded-lg ring-2 ring-primary/40 ring-inset")}>
        {tasks.map((t) => {
          const project = projects.find((p) => p.id === t.projectId)
          return (
            <CardContextMenu key={t.id} task={t} project={project} projects={projects} actions={actions}>
              <TaskCard
                task={t}
                project={project}
                display={display}
                actions={actions}
                readOnly={readOnly}
                open={openTaskId === t.id}
                selected={selected?.has(t.id)}
                focused={focusedId === t.id}
                onPress={(e) => onPressCard(t, e)}
                onFocusCard={() => onFocusCard?.(t)}
              />
            </CardContextMenu>
          )
        })}
        {quickAdd && !readOnly && stage?.id === "intake" && (
          <QuickAdd projects={projects} defaultProjectId={quickAdd.defaultProjectId} open={quickAdd.open} onOpenChange={quickAdd.onOpenChange} onOpenSheet={quickAdd.onOpenSheet} />
        )}
      </KanbanCards>
    </KanbanBoard>
  )
}
