"use client"

import { Skeleton } from "@hardness/ui/components/skeleton"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import { useCallback, useMemo } from "react"
import { cn } from "@hardness/ui/lib/utils"
import { useBoard } from "../hooks/use-board"
import { useNewTaskShortcut } from "../hooks/use-new-task-shortcut"
import { inDoneWindow, orderTasks, parseDisplay } from "../lib/display"
import { applyBoardFilters } from "../lib/filters"
import { BoardColumns } from "./board-columns"
import { BoardHeader } from "./board-header"
import { BoardList } from "./board-list"
import { FilterBar } from "./filter-bar"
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

  const display = parseDisplay(params)
  const query = params.toString()
  // Filter, then the Done window, then the order: every part of the board shows this one list.
  const tasks = useMemo(
    () =>
      board
        ? orderTasks(
            applyBoardFilters(board, params).filter((t) => inDoneWindow(t, display.doneShown)),
            display.order,
          )
        : [],
    [board, query], // eslint-disable-line react-hooks/exhaustive-deps
  )
  const taskId = params.get("task")
  // Clicking the open card again closes it.
  const openTask = (id: string) => setParam("task", id === taskId ? null : id)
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
      <BoardHeader board={board} tasks={tasks} onNewTask={() => setParam("new", "task")} />
      <FilterBar board={board} />
      {display.layout === "list" ? (
        <BoardList board={board} tasks={tasks} display={display} openTaskId={taskId} onOpenTask={openTask} />
      ) : (
        <BoardColumns board={board} tasks={tasks} display={display} openTaskId={taskId} onOpenTask={openTask} />
      )}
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
