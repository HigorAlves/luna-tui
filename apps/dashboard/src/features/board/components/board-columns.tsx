"use client"

import { cn } from "@hardness/ui/lib/utils"
import { KanbanProvider } from "@hardness/ui/components/kanban"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import { useState } from "react"
import { toast } from "@hardness/ui/components/sonner"
import { useAnswerAgent, useMoveTask } from "../hooks/use-board"
import type { DisplaySettings } from "../lib/display"
import { STAGES, STAGE_GROUPS, tasksInStage } from "../lib/stages"
import type { Board, StageId, Task } from "../types"
import { DoneRail } from "./done-rail"
import { StageColumn } from "./stage-column"

/** The stage columns under their Plan, Make and Ship labels, Done folded to a rail. Cards drag (or move by keyboard) between columns. */
/** Groups share the board's width by how many stages they hold, so every column ends up the same width. */
const GROW: Record<number, string> = { 1: "grow", 2: "grow-[2]", 3: "grow-[3]" }

export interface BoardColumnsProps {
  board: Board
  /** Already filtered, inside the Done window and ordered by the board screen. */
  tasks: Task[]
  display: DisplaySettings
  openTaskId: string | null
  onOpenTask: (id: string) => void
}

export function BoardColumns({ board, tasks, onOpenTask }: BoardColumnsProps) {
  const params = useSearchParams()
  const router = useRouter()
  const pathname = usePathname()
  const move = useMoveTask()
  const [doneOpen, setDoneOpen] = useState(false)
  const shown = doneOpen ? tasks : tasks.filter((t) => t.stage !== "done")
  const columns = STAGES.filter((s) => doneOpen || s.id !== "done").map((s) => ({ id: s.id, name: s.name }))
  const items = shown.map((t) => ({ id: t.id, name: t.title, column: t.stage }))

  const moveTo = (id: string, stage: StageId) => move.mutate({ id, stage })
  const addToIntake = () => {
    const next = new URLSearchParams(params.toString())
    next.set("new", "task")
    router.replace(`${pathname}?${next.toString()}`, { scroll: false })
  }

  const answer = useAnswerAgent()
  const onAnswer = (id: string, choice: "allow" | "deny") =>
    answer.mutate(
      { id, answer: choice },
      {
        onSuccess: () => toast.success(`${choice === "allow" ? "Allowed" : "Denied"} for ${id}`),
        onError: (e) => toast.error(e instanceof Error ? e.message : "Couldn't answer"),
      },
    )

  const column = (id: StageId) => {
    const stage = STAGES.find((s) => s.id === id)
    if (!stage) return null
    return (
      <StageColumn
        key={id}
        stage={stage}
        tasks={tasksInStage(shown, id)}
        projects={board.projects}
        onOpenTask={onOpenTask}
        onMove={moveTo}
        onAnswer={onAnswer}
        onAdd={id === "intake" ? addToIntake : undefined}
        onFold={id === "done" ? () => setDoneOpen(false) : undefined}
      />
    )
  }

  return (
    <KanbanProvider
      value={items}
      columns={columns}
      onValueChange={(next) => {
        const moved = next.find((i) => shown.find((t) => t.id === i.id)?.stage !== i.column)
        if (moved) moveTo(moved.id, moved.column as StageId)
      }}
      className="flex min-h-0 flex-1 items-stretch gap-4 overflow-x-auto overflow-y-hidden pb-2"
    >
      {STAGE_GROUPS.map((group) => (
        <section key={group.name} aria-label={group.name} className={cn("flex min-w-fit basis-0 flex-col gap-2", GROW[group.stages.length])}>
          <h3 className="border-b px-1 pb-1 text-[10px] font-bold uppercase tracking-wider text-muted-foreground">{group.name}</h3>
          <div className="flex min-h-0 flex-1 gap-2 overflow-y-auto">
            {group.stages.map(column)}
            {group.name === "Ship" && !doneOpen && <DoneRail count={tasksInStage(tasks, "done").length} onUnfold={() => setDoneOpen(true)} />}
          </div>
        </section>
      ))}
      {doneOpen && (
        <section aria-label="Done" className="flex min-w-fit basis-0 grow flex-col gap-2">
          <h3 className="border-b px-1 pb-1 text-[10px] font-bold uppercase tracking-wider text-transparent" aria-hidden="true">
            Done
          </h3>
          {column("done")}
        </section>
      )}
    </KanbanProvider>
  )
}
