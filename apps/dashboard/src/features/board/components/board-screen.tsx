"use client"

import { Skeleton } from "@hardness/ui/components/skeleton"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import { useCallback } from "react"
import { cn } from "@hardness/ui/lib/utils"
import { useBoard } from "../hooks/use-board"
import { useNewTaskShortcut } from "../hooks/use-new-task-shortcut"
import { BoardColumns } from "./board-columns"
import { BoardHeader } from "./board-header"
import { NewProjectDialog } from "./new-project-dialog"
import { NewTaskDialog } from "./new-task-dialog"
import { TaskInspector } from "./task-inspector"

/**
 * The board: header, the eight stage columns, the inspector beside it and the creation sheets.
 * What is open lives in the URL (`?task=LUNA-45`, `?new=task`, `?new=project`) so it survives a reload and can be linked.
 */
export function BoardScreen() {
  const { data: board, isPending } = useBoard()
  const params = useSearchParams()
  const router = useRouter()
  const pathname = usePathname()

  const setParam = useCallback(
    (key: string, value: string | null) => {
      const next = new URLSearchParams(params.toString())
      if (value === null) next.delete(key)
      else next.set(key, value)
      const qs = next.toString()
      router.replace(qs ? `${pathname}?${qs}` : pathname, { scroll: false })
    },
    [params, pathname, router],
  )

  const taskId = params.get("task")
  const creating = params.get("new")
  useNewTaskShortcut(() => setParam("new", "task"), { enabled: creating === null })

  if (isPending || !board) {
    return (
      <div className="flex flex-col gap-4" aria-busy="true">
        <Skeleton className="h-10 w-80" />
        <div className="flex gap-3">
          {Array.from({ length: 7 }, (_, i) => (
            <Skeleton key={i} className="h-96 w-[150px]" />
          ))}
        </div>
      </div>
    )
  }

  return (
    // While the inspector is open, the board keeps clear of it (480px panel, less the page's own 24px padding).
    <div className={cn("flex min-h-0 flex-1 flex-col gap-4", taskId && "lg:pr-[456px]")}>
      <BoardHeader board={board} onNewTask={() => setParam("new", "task")} />
      <BoardColumns board={board} onOpenTask={(id) => setParam("task", id)} />
      <TaskInspector taskId={taskId} onClose={() => setParam("task", null)} />
      <NewTaskDialog
        open={creating === "task"}
        onOpenChange={(o) => setParam("new", o ? "task" : null)}
        defaultProjectId={params.get("project") ?? board.projects.find((p) => p.folder)?.id ?? null}
      />
      <NewProjectDialog open={creating === "project"} onOpenChange={(o) => setParam("new", o ? "project" : null)} />
    </div>
  )
}
