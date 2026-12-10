"use client"

import { cn } from "@hardness/ui/lib/utils"
import { Flag, Timer } from "lucide-react"
import type { ReactNode } from "react"
import { STAGE_BY_ID } from "../lib/stages"
import type { Project, Task } from "../types"
import { chipClassName } from "./chip-picker"
import { PRIORITY_LABEL, PriorityIcon } from "./priority-icon"
import { ProjectDot } from "./project-dot"
import { StageIcon } from "./stage-icon"
import { PriorityPicker, ProjectPicker, StagePicker, triggerClass } from "./task-pickers"

export const TYPE_LABEL = { bug: "Bug", feature: "Feature", task: "Task", chore: "Chore" } as const

/** A chip that is only a label. */
export function Chip({ children, className }: { children: ReactNode; className?: string }) {
  return <span className={cn(chipClassName, "cursor-default hover:bg-card", className)}>{children}</span>
}

export function Tag({ children }: { children: ReactNode }) {
  return <span className="rounded-full bg-muted px-1.5 text-xs text-muted-foreground">{children}</span>
}

/** "Today, 23:59" reads "Due today"; anything else "Due <when>". */
export function dueLabel(due: string): string {
  return due.toLowerCase().startsWith("today") ? "Due today" : `Due ${due}`
}

/**
 * The chips under a title. Stage and Priority open a picker (a move goes through the gate). The inspector adds Due,
 * "Runs on" and Estimate when set; the full page shows Stage, Priority, Project, Type, Estimate, Due and Labels.
 */
export function TaskChips({ task, project, full = false }: { task: Task; project?: Project; full?: boolean }) {
  const stage = STAGE_BY_ID[task.stage]
  const urgent = task.priority === "urgent"
  return (
    <ul className="flex flex-wrap items-center gap-1.5" aria-label="Task details">
      <li>
        <StagePicker task={task} label={`Stage: ${stage.name}`} className={triggerClass(chipClassName)}>
          <StageIcon stage={task.stage} />
          {stage.name}
        </StagePicker>
      </li>
      <li>
        <PriorityPicker task={task} label={`Priority: ${PRIORITY_LABEL[task.priority]}`} className={triggerClass(chipClassName)}>
          <PriorityIcon priority={task.priority} />
          <span className={cn(urgent && "font-semibold text-state-error-text", task.priority === "none" && "text-muted-foreground")}>
            {PRIORITY_LABEL[task.priority]}
          </span>
        </PriorityPicker>
      </li>
      {full && (
        <li>
          <ProjectPicker task={task} label={`Project: ${project?.name ?? "none"}`} className={triggerClass(chipClassName)}>
            {project ? (
              <>
                <ProjectDot color={project.color} />
                {project.name}
              </>
            ) : (
              <span className="text-muted-foreground">No project</span>
            )}
          </ProjectPicker>
        </li>
      )}
      {full && (
        <li>
          <Chip>{TYPE_LABEL[task.type]}</Chip>
        </li>
      )}
      {!full && task.due && (
        <li>
          <Chip className={task.dueSoon ? "text-state-error-text" : undefined}>
            <Flag aria-hidden="true" className="size-3" />
            {dueLabel(task.due)}
          </Chip>
        </li>
      )}
      {!full && task.projectId && (task.engine ?? task.runsOn) && (
        <li>
          <Chip>Runs on {task.engine ?? task.runsOn}</Chip>
        </li>
      )}
      {(full || task.estimate) && (
        <li>
          <Chip className={task.estimate ? undefined : "text-muted-foreground"}>
            <Timer aria-hidden="true" className="size-3" />
            {task.estimate ?? "No estimate"}
          </Chip>
        </li>
      )}
      {full && task.due && (
        <li>
          <Chip className={task.dueSoon ? "text-state-error-text" : undefined}>
            <Flag aria-hidden="true" className="size-3" />
            {dueLabel(task.due)}
          </Chip>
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
