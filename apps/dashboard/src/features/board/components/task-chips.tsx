import { cn } from "@hardness/ui/lib/utils"
import type { ReactNode } from "react"
import { STAGE_BY_ID } from "../lib/stages"
import type { Project, Task } from "../types"
import { PRIORITY_LABEL, PriorityIcon } from "./priority-icon"
import { ProjectDot } from "./project-dot"
import { StageIcon } from "./stage-icon"

const TYPE_LABEL = { bug: "Bug", feature: "Feature", task: "Task", chore: "Chore" } as const

export function Chip({ children, className }: { children: ReactNode; className?: string }) {
  return (
    <span className={cn("inline-flex h-6 items-center gap-1.5 whitespace-nowrap rounded-sm bg-card px-2 text-xs ring-1 ring-border", className)}>
      {children}
    </span>
  )
}

/** "Today, 23:59" reads "Due today"; anything else "Due <when>". */
export function dueLabel(due: string): string {
  return due.toLowerCase().startsWith("today") ? "Due today" : `Due ${due}`
}

/** The chips under a title. The inspector shows four; the full page adds project, type and labels. */
export function TaskChips({ task, project, full = false }: { task: Task; project?: Project; full?: boolean }) {
  return (
    <ul className="flex flex-wrap items-center gap-1.5" aria-label="Task details">
      <li>
        <Chip>
          <StageIcon stage={task.stage} />
          {STAGE_BY_ID[task.stage].name}
        </Chip>
      </li>
      {task.priority !== "none" && (
        <li>
          <Chip className={task.priority === "urgent" ? "text-state-error-text" : undefined}>
            <PriorityIcon priority={task.priority} />
            {PRIORITY_LABEL[task.priority]}
          </Chip>
        </li>
      )}
      {full && (
        <li>
          <Chip>
            {project && <ProjectDot color={project.color} />}
            {project?.name ?? task.projectId}
          </Chip>
        </li>
      )}
      {full && (
        <li>
          <Chip>{TYPE_LABEL[task.type]}</Chip>
        </li>
      )}
      {task.estimate && (
        <li>
          <Chip>{task.estimate}</Chip>
        </li>
      )}
      {task.due && (
        <li>
          <Chip className={task.dueSoon ? "text-state-error-text" : undefined}>{dueLabel(task.due)}</Chip>
        </li>
      )}
      {full && task.labels.length > 0 && (
        <li>
          <Chip>
            {task.labels.map((l) => (
              <Tag key={l}>{l}</Tag>
            ))}
          </Chip>
        </li>
      )}
    </ul>
  )
}

export function Tag({ children }: { children: ReactNode }) {
  return <span className="rounded-full bg-muted px-1.5 text-xs text-muted-foreground">{children}</span>
}
