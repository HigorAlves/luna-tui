"use client"

import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from "@hardness/ui/components/dropdown-menu"
import { toast } from "@hardness/ui/components/sonner"
import { cn } from "@hardness/ui/lib/utils"
import { CheckIcon } from "lucide-react"
import type { ReactNode } from "react"
import { useBoard, useMoveTask, useSetPriority, useSetProject } from "../hooks/use-board"
import { STAGES, placement } from "../lib/stages"
import type { Priority, Task } from "../types"
import { PRIORITY_LABEL, PriorityIcon } from "./priority-icon"
import { ProjectDot } from "./project-dot"
import { StageIcon } from "./stage-icon"

export const PRIORITIES: Priority[] = ["urgent", "high", "medium", "low", "none"]
const PRIORITY_KEY: Record<Priority, string> = { urgent: "1", high: "2", medium: "3", low: "4", none: "0" }

const reason = (e: unknown) => (e instanceof Error ? e.message : "That didn't work")

interface PickerProps {
  task: Task
  /** What the trigger shows. */
  children: ReactNode
  /** The trigger's name for assistive tech, e.g. "Stage: Build". */
  label: string
  className?: string
}

function Menu({ label, className, children, items }: Omit<PickerProps, "task"> & { items: ReactNode }) {
  return (
    <DropdownMenu>
      <DropdownMenuTrigger render={<button type="button" aria-label={label} />} className={className}>
        {children}
      </DropdownMenuTrigger>
      <DropdownMenuContent align="start" className="w-auto min-w-48">
        {items}
      </DropdownMenuContent>
    </DropdownMenu>
  )
}

/** Move to another stage. Every move goes through the gate (`placement`): a refused stage is disabled and says why. */
export function StagePicker({ task, ...props }: PickerProps) {
  const { data: board } = useBoard()
  const move = useMoveTask()
  const project = board?.projects.find((p) => p.id === task.projectId)
  return (
    <Menu
      {...props}
      items={STAGES.map((s) => {
        const p = placement(task, s.id, project)
        const here = s.id === task.stage
        return (
          <DropdownMenuItem
            key={s.id}
            disabled={!here && !p.ok}
            title={!here && !p.ok ? p.hint : s.what}
            onClick={() => {
              if (here) return
              move.mutate({ id: task.id, stage: s.id }, { onError: (e) => toast.error(reason(e)) })
            }}
          >
            <StageIcon stage={s.id} />
            <span className="flex-1">{s.name}</span>
            {here && <CheckIcon aria-hidden="true" className="text-primary" />}
          </DropdownMenuItem>
        )
      })}
    />
  )
}

export function PriorityPicker({ task, ...props }: PickerProps) {
  const set = useSetPriority()
  return (
    <Menu
      {...props}
      items={PRIORITIES.map((p) => (
        <DropdownMenuItem
          key={p}
          onClick={() => p !== task.priority && set.mutate({ id: task.id, priority: p }, { onError: (e) => toast.error(reason(e)) })}
        >
          <PriorityIcon priority={p} />
          <span className="flex-1">{PRIORITY_LABEL[p]}</span>
          {p === task.priority ? <CheckIcon aria-hidden="true" className="text-primary" /> : <kbd className="text-xs text-muted-foreground">{PRIORITY_KEY[p]}</kbd>}
        </DropdownMenuItem>
      ))}
    />
  )
}

export function ProjectPicker({ task, ...props }: PickerProps) {
  const { data: board } = useBoard()
  const set = useSetProject()
  const pick = (projectId: string | null) => set.mutate({ id: task.id, projectId }, { onError: (e) => toast.error(reason(e)) })
  return (
    <Menu
      {...props}
      items={
        <>
          {(board?.projects ?? []).map((p) => (
            <DropdownMenuItem key={p.id} onClick={() => p.id !== task.projectId && pick(p.id)}>
              <ProjectDot color={p.color} className="size-2" />
              <span className="flex-1">{p.name}</span>
              {p.id === task.projectId && <CheckIcon aria-hidden="true" className="text-primary" />}
            </DropdownMenuItem>
          ))}
          <DropdownMenuItem onClick={() => task.projectId && pick(null)}>
            <span className="flex-1 text-muted-foreground">No project</span>
            {!task.projectId && <CheckIcon aria-hidden="true" className="text-primary" />}
          </DropdownMenuItem>
        </>
      }
    />
  )
}

export const triggerClass = (extra?: string) =>
  cn("outline-none focus-visible:ring-3 focus-visible:ring-ring/50 data-[popup-open]:bg-accent", extra)
