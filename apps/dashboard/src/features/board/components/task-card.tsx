"use client"

import { BorderBeam } from "@hardness/ui/components/border-beam"
import { KanbanCard } from "@hardness/ui/components/kanban"
import { cn } from "@hardness/ui/lib/utils"
import type { MouseEvent, ReactNode } from "react"
import { useReducedMotion } from "@/shared/hooks/use-reduced-motion"
import type { Project, StageId, Task } from "../types"
import { PriorityIcon } from "./priority-icon"
import { ProjectDot } from "./project-dot"

export type CardAnswer = "allow" | "deny"

interface TaskCardProps {
  task: Task
  project?: Project
  onOpen: (id: string) => void
  /** A card button that moves the card (Start, Approve, Looks right). */
  onMove: (stage: StageId) => void
  /** Allow / Deny on an agent's ask. */
  onAnswer?: (answer: CardAnswer) => void
}

const CHIP = "inline-flex items-center rounded-sm px-1.5 py-px text-xs whitespace-nowrap"
const ACTION = "rounded-xs px-2 py-0.5 text-xs font-semibold outline-none focus-visible:ring-2 focus-visible:ring-ring"
const PRIMARY = cn(ACTION, "bg-primary text-primary-foreground hover:bg-primary/85")
const QUIET = cn(ACTION, "bg-muted font-normal text-foreground hover:bg-muted/70")

/** A button on a card acts alone: it neither starts a drag nor opens the inspector. */
const alone = (fn: () => void) => (e: MouseEvent) => {
  e.stopPropagation()
  fn()
}

function Chip({ children, tone }: { children: ReactNode; tone?: "error" | "finished" }) {
  return (
    <span
      className={cn(
        CHIP,
        tone === "error" && "bg-state-error/15 text-state-error-text",
        tone === "finished" && "bg-state-finished/15 text-state-finished-text",
        !tone && "bg-muted text-muted-foreground",
      )}
    >
      {children}
    </span>
  )
}

function lineOf(task: Task): string | undefined {
  if (task.state === "waiting") return task.ask ?? task.line
  if (task.line) return task.line
  if (task.state === "working") return task.agent?.step
  if (task.state === "approval") return "Ready for your approval"
  if (task.state === "evidence" && task.evidence) {
    const done = task.criteria.filter((c) => c.done).length
    return `${done}/${task.criteria.length} criteria · seen by you: ${task.evidence.seen ? "yes" : "no"}`
  }
  if (task.pr) return `PR #${task.pr.number}`
  return undefined
}

/** One card, three lines at most: id, title, one line about now. Chips only when they say something (canvas: the card in each state). */
export function TaskCard({ task, project, onOpen, onMove, onAnswer }: TaskCardProps) {
  const reducedMotion = useReducedMotion()
  const { state } = task
  const planning = task.stage === "triage" || task.stage === "approved"
  const line = lineOf(task)
  const progress = Math.round((task.agent?.progress ?? 0) * 100)
  const showStart = state === "ready" && Boolean(project?.folder)
  const shots = task.evidence?.shots ?? 0

  return (
    <KanbanCard
      id={task.id}
      name={task.title}
      onClick={() => onOpen(task.id)}
      className={cn(
        "relative flex flex-col gap-1.5 rounded-md p-2 text-left",
        state === "working" && (reducedMotion ? "ring-2 ring-state-working" : "ring-1 ring-state-working/35"),
        state === "waiting" && "mt-2 ring-2 ring-state-approval",
        state === "approval" && "ring-1 ring-primary/45",
      )}
    >
      {state === "waiting" && (
        <span className="absolute -top-2 left-2.5 rounded-xs bg-state-approval px-1.5 py-px text-[10px] font-bold text-white">Waiting on you</span>
      )}
      <div className="flex items-center gap-1.5">
        {task.priority === "urgent" && <PriorityIcon priority="urgent" />}
        <span className="font-mono text-xs text-muted-foreground">{task.id}</span>
        {project && <ProjectDot color={project.color} />}
        {showStart && (
          <button type="button" className={cn(PRIMARY, "ml-auto")} onClick={alone(() => onMove("build"))}>
            Start
          </button>
        )}
      </div>
      <button type="button" className="rounded-xs text-left text-sm font-medium leading-snug outline-none focus-visible:ring-2 focus-visible:ring-ring">
        {task.title}
      </button>

      {(planning || task.type === "bug") && (
        <div className="flex flex-wrap gap-1">
          {task.type === "bug" && <span className={cn(CHIP, "bg-state-error/15 text-state-error-text")}>bug</span>}
          {planning && task.criteria.length > 0 && <Chip>{task.criteria.length} criteria</Chip>}
          {planning && task.estimate && <Chip>{task.estimate}</Chip>}
        </div>
      )}
      {state === "checks-failing" && (
        <div>
          <Chip tone="error">{task.checksFailing ?? 1} checks failing</Chip>
        </div>
      )}
      {state === "ready-to-merge" && (
        <div>
          <Chip tone="finished">Ready to merge</Chip>
        </div>
      )}
      {state === "evidence" && (
        <div className="flex items-center gap-1" aria-hidden="true">
          {[0, 1].slice(0, Math.min(2, shots)).map((i) => (
            <span key={i} className="h-6 w-10 rounded-xs bg-accent" />
          ))}
          {shots > 2 && <Chip>+{shots - 2}</Chip>}
        </div>
      )}

      {line && <p className={cn("truncate text-xs text-muted-foreground", state === "waiting" && "text-state-approval-text", state === "approval" && "text-primary")}>{line}</p>}

      {state === "working" && (
        <div
          role="progressbar"
          aria-label="Agent progress"
          aria-valuemin={0}
          aria-valuemax={100}
          aria-valuenow={progress}
          className="h-[3px] overflow-hidden rounded-full bg-muted"
        >
          <span className="block h-full rounded-full bg-state-working" style={{ width: `${progress}%` }} />
        </div>
      )}
      {state === "waiting" && (
        <div className="flex gap-1">
          <button type="button" className={PRIMARY} onClick={alone(() => onAnswer?.("allow"))}>
            Allow
          </button>
          <button type="button" className={QUIET} onClick={alone(() => onAnswer?.("deny"))}>
            Deny
          </button>
        </div>
      )}
      {state === "approval" && (
        <div className="flex items-center gap-1.5">
          <button type="button" className={PRIMARY} onClick={alone(() => onMove("approved"))}>
            Approve
          </button>
          <button type="button" className="rounded-xs text-xs text-muted-foreground outline-none hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring" onClick={alone(() => onOpen(task.id))}>
            Edit criteria
          </button>
        </div>
      )}
      {state === "evidence" && task.evidence?.seen && (
        <div>
          <button type="button" className={PRIMARY} onClick={alone(() => onMove("ship"))}>
            Looks right
          </button>
        </div>
      )}
      {state === "working" && !reducedMotion && (
        // Magic UI Border Beam: an agent is working. The static frame stands in for it under Reduce Motion.
        <span data-slot="working-beam" aria-hidden="true" className="pointer-events-none absolute inset-0 rounded-[inherit]">
          <BorderBeam size={60} duration={5} borderWidth={1.5} colorFrom="var(--state-working)" colorTo="var(--primary)" />
        </span>
      )}
    </KanbanCard>
  )
}
