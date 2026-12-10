"use client"

import { cn } from "@hardness/ui/lib/utils"
import { Bug, CheckCircle2, Circle, type LucideIcon, Sparkles, Wrench } from "lucide-react"
import { type DisplaySettings, groupTasks } from "../lib/display"
import type { Board, GitHubAttention, Task, TaskType } from "../types"
import { PriorityIcon } from "./priority-icon"
import { StageIcon } from "./stage-icon"

const TYPE_ICON: Partial<Record<TaskType, { icon: LucideIcon; label: string }>> = {
  bug: { icon: Bug, label: "Bug" },
  feature: { icon: Sparkles, label: "Feature" },
  chore: { icon: Wrench, label: "Chore" },
}

const ATTENTION: Record<GitHubAttention, { text: string; bad?: boolean }> = {
  "checks-failing": { text: "Checks failing", bad: true },
  "changes-asked": { text: "Changes asked" },
  conflicts: { text: "Conflicts", bad: true },
  "ready-to-merge": { text: "Ready to merge" },
  "review-asked": { text: "Review asked" },
}

/** What the run's ring says: blue while it works, amber while it waits, red when it failed. */
const RING: Partial<Record<Task["state"], string>> = {
  working: "border-state-working",
  waiting: "border-state-approval",
  "checks-failing": "border-state-error",
}

const hasRun = (t: Task) => t.runs.length > 0 || t.agent !== undefined || t.state === "working" || t.state === "waiting"

function runLine(t: Task): string | undefined {
  if (t.state === "waiting") return t.ask ?? t.line
  return t.line ?? t.agent?.step
}

interface BoardListProps {
  board: Board
  /** Already filtered, in the Done window and ordered: the board shows this one list. */
  tasks: Task[]
  display: DisplaySettings
  onOpenTask: (id: string) => void
  openTaskId?: string | null
  /** Makes the done circle a button ("Mark as done" / "Mark as not done"). */
  onToggleDone?: (task: Task) => void
}

function Row({ task, open, onOpenTask, onToggleDone }: { task: Task; open: boolean; onOpenTask: (id: string) => void; onToggleDone?: (task: Task) => void }) {
  const done = task.stage === "done"
  const DoneIcon = done ? CheckCircle2 : Circle
  const type = TYPE_ICON[task.type]
  const line = hasRun(task) ? runLine(task) : undefined
  const pr = task.pr ? (task.github ? ATTENTION[task.github] : undefined) : undefined
  return (
    <li
      aria-current={open || undefined}
      className={cn("relative flex items-center gap-2 rounded-md px-2.5 py-1.5 text-[12.5px] hover:bg-muted/60", open && "bg-accent")}
    >
      {onToggleDone ? (
        <button
          type="button"
          aria-label={done ? "Mark as not done" : "Mark as done"}
          onClick={() => onToggleDone(task)}
          className="relative z-10 rounded-full outline-none focus-visible:ring-2 focus-visible:ring-ring"
        >
          <DoneIcon aria-hidden="true" className={cn("size-3.5", done ? "text-state-finished-text" : "text-muted-foreground")} />
        </button>
      ) : (
        <DoneIcon aria-hidden="true" className={cn("size-3.5 shrink-0", done ? "text-state-finished-text" : "text-muted-foreground")} />
      )}
      <span className="font-mono text-[11px] text-muted-foreground">{task.id}</span>
      {type && <type.icon role="img" aria-label={type.label} className="size-3 shrink-0 text-muted-foreground" />}
      <button
        type="button"
        onClick={() => onOpenTask(task.id)}
        className={cn(
          "min-w-0 truncate rounded-xs text-left outline-none after:absolute after:inset-0 focus-visible:ring-2 focus-visible:ring-ring",
          done && "text-muted-foreground line-through",
        )}
      >
        {task.title}
      </button>
      <span className="flex-1" />
      {task.estimate && <span className="text-[11px] tabular-nums text-muted-foreground">{task.estimate}</span>}
      {hasRun(task) && <span aria-hidden="true" className={cn("size-2.5 shrink-0 rounded-full border-2", RING[task.state] ?? "border-muted-foreground/40")} />}
      {line && <span className={cn("max-w-[260px] truncate text-[11px]", task.state === "waiting" ? "text-state-approval-text" : "text-muted-foreground")}>{line}</span>}
      {task.pr && (
        <span className={cn("shrink-0 text-[10.5px]", pr?.bad ? "text-state-error-text" : "text-muted-foreground")}>
          PR #{task.pr.number}
          {pr ? ` · ${pr.text}` : ""}
        </span>
      )}
      <PriorityIcon priority={task.priority} />
    </li>
  )
}

/**
 * The List layout (BoardView.swift listRow): rows grouped under the same columns the board draws, as sections.
 * Each row has the done circle, id, type icon, title, time, the run ring and line, the PR chip and the priority.
 */
export function BoardList({ board, tasks, display, onOpenTask, openTaskId = null, onToggleDone }: BoardListProps) {
  const { columns } = groupTasks(tasks, display.groupBy, board.projects)
  const sections = columns.filter((c) => c.tasks.length > 0)
  if (sections.length === 0) return <p className="py-6 text-center text-sm text-muted-foreground">No task matches.</p>
  return (
    <div className="flex min-h-0 flex-1 flex-col gap-4 overflow-y-auto pb-4">
      {sections.map((c) => (
        <section key={c.id} aria-labelledby={`list-${c.id}`} className="flex flex-col gap-0.5">
          <h3 id={`list-${c.id}`} className="flex items-center gap-1.5 px-2.5 pb-1 text-[11.5px] font-semibold">
            {c.stage && <StageIcon stage={c.stage} />}
            {c.title}
            <span className="font-medium text-muted-foreground">{c.tasks.length}</span>
          </h3>
          <ul className="flex flex-col">
            {c.tasks.map((t) => (
              <Row key={t.id} task={t} open={t.id === openTaskId} onOpenTask={onOpenTask} onToggleDone={onToggleDone} />
            ))}
          </ul>
        </section>
      ))}
    </div>
  )
}
