"use client"

import { Button } from "@hardness/ui/components/button"
import { KanbanProvider, type KanbanMoveDetails } from "@hardness/ui/components/kanban"
import { toast } from "@hardness/ui/components/sonner"
import { cn } from "@hardness/ui/lib/utils"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import { type MouseEvent, useEffect, useMemo, useRef, useState } from "react"
import {
  useAnswerAgent,
  useApprove,
  useDeleteTasks,
  useDuplicate,
  useHold,
  useLooksRight,
  useMoveTask,
  useRestoreTasks,
  useSetDone,
  useSetPriority,
  useSetProject,
  useUndoApprove,
} from "../hooks/use-board"
import { type BoardAction, stepFocus, useBoardKeys } from "../hooks/use-board-keys"
import { type DisplaySettings, groupTasks } from "../lib/display"
import { STAGES, STAGE_BY_ID, STAGE_GROUPS, type Placement, placement } from "../lib/stages"
import type { Board, Project, StageId, Task } from "../types"
import { BulkBar } from "./bulk-bar"
import { DoneRail, useDoneOpen } from "./done-rail"
import { type ColumnHint, StageColumn } from "./stage-column"
import { type CardActions, canStart } from "./task-card"

export interface BoardColumnsProps {
  board: Board
  /** Already filtered, inside the Done window and ordered by the board screen. */
  tasks: Task[]
  display: DisplaySettings
  openTaskId: string | null
  onOpenTask: (id: string) => void
}

/** The URL params that narrow the board: Clear filters removes them. */
const FILTER_PARAMS = ["view", "project", "stage", "type", "priority", "label", "agent", "runs", "due", "q", "search"]

const isFiltering = (params: URLSearchParams) => FILTER_PARAMS.some((k) => params.has(k) && !(k === "view" && params.get(k) === "everything") && params.get(k) !== "")

/** Groups share the board's width by how many open columns they hold, so every column ends up the same width. */
const GROUP_WIDTH: Record<number, string> = {
  1: "grow min-w-[150px]",
  2: "grow-2 min-w-[308px]",
  3: "grow-3 min-w-[466px]",
}

const fail = (e: unknown) => toast.error(e instanceof Error ? e.message : "Couldn't do that")

/** The eight stage columns under their Plan, Make and Ship labels, Done folded to a rail; any other grouping is read-only. */
export function BoardColumns({ board, tasks, display, openTaskId, onOpenTask }: BoardColumnsProps) {
  const params = useSearchParams()
  const router = useRouter()
  const pathname = usePathname()
  const rootRef = useRef<HTMLDivElement>(null)

  const [doneOpen, setDoneOpen] = useDoneOpen()
  const [selectedIds, setSelectedIds] = useState<ReadonlySet<string>>(new Set())
  const [focusId, setFocusId] = useState<string | null>(null)
  const [quickAddOpen, setQuickAddOpen] = useState(false)
  const [held, setHeld] = useState<string | null>(null)
  const [overColumn, setOverColumn] = useState<string | null>(null)
  const [refocus, setRefocus] = useState<{ id: string; n: number } | null>(null)
  const dragging = useRef(false)

  const move = useMoveTask()
  const approve = useApprove()
  const looksRight = useLooksRight()
  const hold = useHold()
  const undoApprove = useUndoApprove()
  const setDone = useSetDone()
  const setPriority = useSetPriority()
  const setProject = useSetProject()
  const duplicate = useDuplicate()
  const answer = useAnswerAgent()
  const del = useDeleteTasks()
  const restore = useRestoreTasks()

  const grouped = useMemo(() => groupTasks(tasks, display.groupBy, board.projects), [tasks, display.groupBy, board.projects])
  const readOnly = grouped.readOnly
  const byId = useMemo(() => new Map(tasks.map((t) => [t.id, t])), [tasks])
  const selected = useMemo(() => new Set([...selectedIds].filter((id) => byId.has(id))), [selectedIds, byId])
  const projectOf = (t: Task): Project | undefined => board.projects.find((p) => p.id === t.projectId)

  const columns = readOnly ? grouped.columns : grouped.columns.filter((c) => c.stage !== "done" || doneOpen)
  const doneCount = grouped.columns.find((c) => c.stage === "done")?.tasks.length ?? 0
  const grid = columns.map((c) => c.tasks.map((t) => t.id))

  // ---- what a card, its menu, the pill and the keys can do ------------------------------------------------------

  const perform = (task: Task, p: Extract<Placement, { ok: true }>) => {
    if (p.via === "approve") approve.mutate({ id: task.id }, { onError: fail })
    else if (p.via === "looks-right") looksRight.mutate({ id: task.id }, { onError: fail })
    else move.mutate({ id: task.id, stage: p.to }, { onError: fail })
  }

  /** A move through the gate. A refused one doesn't happen, and says why. */
  const moveTo = (task: Task, stage: StageId) => {
    if (stage === task.stage) return
    const p = placement(task, stage, projectOf(task))
    if (!p.ok) {
      if (p.hint) toast.error(p.hint)
      return
    }
    perform(task, p)
  }

  const moveMany = (ids: string[], stage: StageId) => {
    const refused: string[] = []
    for (const id of ids) {
      const task = byId.get(id)
      if (!task || task.stage === stage) continue
      const p = placement(task, stage, projectOf(task))
      if (p.ok) perform(task, p)
      else refused.push(p.hint)
    }
    if (refused.length) toast.error(refused.length === 1 ? refused[0] : `${refused.length} cards can't go to ${STAGE_BY_ID[stage].name}: ${refused[0]}`)
  }

  const deleteIds = (ids: string[]) => {
    if (ids.length === 0) return
    del.mutate(ids, {
      onSuccess: (removed) => {
        setSelectedIds(new Set())
        if (openTaskId && ids.includes(openTaskId)) onOpenTask(openTaskId)
        toast(ids.length === 1 ? `Deleted ${ids[0]}` : `Deleted ${ids.length} tasks`, {
          duration: 6000,
          action: { label: "Undo", onClick: () => restore.mutate(removed, { onError: fail }) },
        })
      },
      onError: fail,
    })
  }

  const actions: CardActions = {
    start: (task) => moveTo(task, "build"),
    approve: (task) => approve.mutate({ id: task.id }, { onError: fail }),
    hold: (task) => hold.mutate({ id: task.id }, { onError: fail }),
    looksRight: (task) => looksRight.mutate({ id: task.id }, { onError: fail }),
    undoApprove: (task) => undoApprove.mutate({ id: task.id }, { onError: fail }),
    // The machine isn't connected yet: these say what they would do.
    raise: (task) => toast.success(`Budget raised to ${task.budgetPaused?.raiseTo} for ${task.id}`),
    answer: (task, choice) =>
      answer.mutate(
        { id: task.id, answer: choice },
        { onSuccess: () => toast.success(`${choice === "allow" ? "Allowed" : "Denied"} for ${task.id}`), onError: fail },
      ),
    openSession: (task) => toast(`Opening the session for ${task.id}`),
    openPullRequest: (task) => toast(`Opening PR #${task.pr?.number}`),
    openCard: (task) => {
      if (openTaskId !== task.id) onOpenTask(task.id)
    },
    openFull: (task) => router.push(`/dashboard/board/tasks/${task.id}`),
    setDone: (task, done) => setDone.mutate({ id: task.id, done }, { onError: fail }),
    moveTo,
    setProject: (task, projectId) => setProject.mutate({ id: task.id, projectId }, { onError: fail }),
    duplicate: (task) => duplicate.mutate({ id: task.id }, { onError: fail }),
    remove: (task) => deleteIds(selected.has(task.id) ? [...selected] : [task.id]),
  }

  // ---- selection, focus and the click --------------------------------------------------------------------------

  const focusCard = (id: string) => {
    setFocusId(id)
    setRefocus((r) => ({ id, n: (r?.n ?? 0) + 1 }))
  }

  useEffect(() => {
    if (!refocus) return
    const frame = requestAnimationFrame(() => {
      const card = Array.from(rootRef.current?.querySelectorAll<HTMLElement>("[data-kanban-card]") ?? []).find((c) => c.dataset.kanbanCard === refocus.id)
      card?.focus()
    })
    return () => cancelAnimationFrame(frame)
  }, [refocus])

  const toggleSelected = (id: string) =>
    setSelectedIds((prev) => {
      const next = new Set([...prev].filter((x) => byId.has(x)))
      if (!next.delete(id)) next.add(id)
      return next
    })

  const onPressCard = (task: Task, e: MouseEvent) => {
    setFocusId(task.id)
    if (e.shiftKey || e.metaKey || e.ctrlKey) {
      toggleSelected(task.id)
      return
    }
    if (dragging.current) return
    if (selected.size) setSelectedIds(new Set())
    onOpenTask(task.id)
  }

  // ---- the keyboard ---------------------------------------------------------------------------------------------

  const targets = (): string[] => (selected.size ? [...selected] : focusId && byId.has(focusId) ? [focusId] : [])
  const focused = focusId ? byId.get(focusId) : undefined

  const onKey = (action: BoardAction, event: KeyboardEvent): boolean => {
    const target = event.target as HTMLElement | null
    // Space and Return on a button inside the card press that button.
    const onCard = !target || target === document.body || target.hasAttribute("data-kanban-card")
    switch (action.kind) {
      case "focusUp":
      case "focusDown":
      case "focusLeft":
      case "focusRight": {
        if (!onCard) return false
        const next = stepFocus(grid, focusId && byId.has(focusId) ? focusId : null, action.kind)
        if (!next) return false
        focusCard(next)
        return true
      }
      case "open":
        if (!onCard || !focused) return false
        if (openTaskId !== focused.id) onOpenTask(focused.id)
        return true
      case "openSheet":
        if (!onCard || !focused) return false
        actions.openFull(focused)
        return true
      case "close":
        if (dragging.current) return false
        if (selected.size) setSelectedIds(new Set())
        else if (openTaskId) onOpenTask(openTaskId)
        else return false
        return true
      case "delete": {
        const ids = targets()
        if (!onCard || ids.length === 0) return false
        deleteIds(ids)
        return true
      }
      case "quickAdd":
        if (readOnly) return false
        setQuickAddOpen(true)
        return true
      case "start":
        if (!focused) return false
        if (canStart(focused, projectOf(focused))) actions.start(focused)
        return true
      case "openSession":
        if (!focused) return false
        actions.openSession(focused)
        return true
      case "openPullRequest":
        if (!focused?.pr) return false
        actions.openPullRequest(focused)
        return true
      case "toggleDone": {
        const ids = targets()
        if (ids.length === 0) return false
        for (const id of ids) {
          const t = byId.get(id)
          if (t) actions.setDone(t, t.stage !== "done")
        }
        return true
      }
      case "priority": {
        const ids = targets()
        if (ids.length === 0) return false
        for (const id of ids) setPriority.mutate({ id, priority: action.priority }, { onError: fail })
        return true
      }
      case "moveToColumn": {
        const stage = readOnly ? undefined : columns[action.index]?.stage
        const ids = targets()
        if (!stage || ids.length === 0) return false
        moveMany(ids, stage)
        return true
      }
      case "moveLeft":
      case "moveRight": {
        if (readOnly || !focused) return false
        const at = columns.findIndex((c) => c.stage === focused.stage)
        const next = columns[at + (action.kind === "moveLeft" ? -1 : 1)]?.stage
        if (next) {
          moveTo(focused, next)
          focusCard(focused.id)
        }
        return true
      }
      default:
        // New task and search belong to the screen.
        return false
    }
  }

  useBoardKeys({ scope: rootRef, onAction: onKey })

  // ---- drag and drop --------------------------------------------------------------------------------------------

  // The kanban tells us when a card is picked up and dropped, not what it is over: follow the pointer to the column.
  useEffect(() => {
    if (!held) {
      setOverColumn(null)
      return
    }
    const onMove = (e: PointerEvent) => {
      const column = document.elementsFromPoint(e.clientX, e.clientY).find((n): n is HTMLElement => n instanceof HTMLElement && n.dataset.kanbanColumn !== undefined)
      setOverColumn(column?.dataset.kanbanColumn ?? null)
    }
    window.addEventListener("pointermove", onMove)
    return () => window.removeEventListener("pointermove", onMove)
  }, [held])

  const onMoveStart = (d: KanbanMoveDetails) => {
    if (readOnly) return
    dragging.current = true
    setHeld(d.id)
  }

  const onMoveEnd = (d: KanbanMoveDetails) => {
    setHeld(null)
    // The click that ends a drag must not open the card.
    setTimeout(() => {
      dragging.current = false
    }, 0)
    if (readOnly || !d.to || d.to.column === d.from.column) return
    const task = byId.get(d.id)
    if (task) moveTo(task, d.to.column as StageId)
  }

  const heldTask = held ? byId.get(held) : undefined
  const hintFor = (stage: StageId | undefined): ColumnHint | null => {
    if (!stage || !heldTask || overColumn !== stage) return null
    const p = placement(heldTask, stage, projectOf(heldTask))
    return p.hint ? { text: p.hint, ok: p.ok } : null
  }

  // ---- filters --------------------------------------------------------------------------------------------------

  const filtering = isFiltering(params)
  const clearFilters = () => {
    const next = new URLSearchParams(params.toString())
    for (const k of FILTER_PARAMS) next.delete(k)
    const qs = next.toString()
    router.replace(qs ? `${pathname}?${qs}` : pathname, { scroll: false })
  }
  const open = (list: Task[]) => list.filter((t) => t.stage !== "done").length
  const hidden = filtering ? open(board.tasks) - open(tasks) : 0

  const projectFilter = params.get("project")?.split(",").filter(Boolean) ?? []
  const filteredProject = projectFilter.length === 1 ? board.projects.find((p) => p.id === projectFilter[0]) : undefined
  const skippedFor = (stage: StageId | undefined) =>
    filteredProject && ((stage === "triage" && filteredProject.skipsTriage) || (stage === "evidence" && filteredProject.skipsEvidence)) ? filteredProject.name : undefined
  const defaultProjectId = projectFilter[0] ?? board.projects.find((p) => p.folder)?.id ?? null

  if (tasks.length === 0 && filtering) {
    return (
      <div className="flex min-h-0 flex-1 flex-col items-center justify-center gap-3 text-sm text-muted-foreground">
        <p>No task matches.</p>
        <Button variant="outline" size="sm" onClick={clearFilters}>
          Clear filters
        </Button>
      </div>
    )
  }

  // ---- render ---------------------------------------------------------------------------------------------------

  const column = (c: (typeof columns)[number]) => {
    const stage = c.stage ? STAGE_BY_ID[c.stage] : undefined
    return (
      <StageColumn
        key={c.id}
        id={c.id}
        title={c.title}
        stage={stage}
        tasks={c.tasks}
        projects={board.projects}
        display={display}
        actions={actions}
        readOnly={readOnly}
        hint={hintFor(c.stage)}
        skippedFor={skippedFor(c.stage)}
        openTaskId={openTaskId}
        selected={selected}
        focusedId={focusId}
        onPressCard={onPressCard}
        onFocusCard={(t) => setFocusId(t.id)}
        quickAdd={
          c.stage === "intake"
            ? { defaultProjectId, open: quickAddOpen, onOpenChange: setQuickAddOpen, onOpenSheet: () => router.replace(`${pathname}?${new URLSearchParams([...params.entries(), ["new", "task"]]).toString()}`, { scroll: false }) }
            : undefined
        }
        onFold={c.stage === "done" ? () => setDoneOpen(false) : undefined}
      />
    )
  }

  // Every task once, in its first column: the kanban only needs them to name a card and to find where it came from.
  const seen = new Set<string>()
  const items = columns.flatMap((c) => c.tasks.filter((t) => !seen.has(t.id) && seen.add(t.id)).map((t) => ({ id: t.id, name: t.title, column: c.id })))
  const kanbanColumns = columns.map((c) => ({ id: c.id, name: c.title }))
  if (!readOnly && !doneOpen) kanbanColumns.push({ id: "done", name: "Done" })

  return (
    <div ref={rootRef} className="flex min-h-0 flex-1 flex-col gap-2">
      <KanbanProvider
        value={items}
        columns={kanbanColumns}
        onMoveStart={onMoveStart}
        onMoveEnd={onMoveEnd}
        className="flex min-h-0 flex-1 items-stretch gap-2 overflow-x-auto overflow-y-hidden pb-2"
      >
        {readOnly
          ? columns.map(column)
          : STAGE_GROUPS.map((group) => {
              const openStages = group.stages.filter((s) => s !== "done" || doneOpen)
              const rail = group.stages.includes("done") && !doneOpen
              return (
                <section key={group.name} aria-label={group.name} className={cn("flex min-h-0 basis-0 flex-col gap-2", GROUP_WIDTH[openStages.length], rail && openStages.length === 1 && "min-w-[192px]")}>
                  <h3 className="border-b border-foreground/8 px-1 pb-1 text-[10px] font-bold tracking-[0.07em] text-muted-foreground uppercase">{group.name}</h3>
                  <div className="flex min-h-0 flex-1 gap-2">
                    {openStages.map((s) => columns.find((c) => c.stage === s)).map((c) => c && column(c))}
                    {rail && <DoneRail count={doneCount} onUnfold={() => setDoneOpen(true)} />}
                  </div>
                </section>
              )
            })}
      </KanbanProvider>
      {hidden > 0 && tasks.length > 0 && (
        <p className="flex items-center gap-2 text-xs text-muted-foreground">
          {hidden} hidden by filters
          <button type="button" onClick={clearFilters} className="rounded-xs text-primary outline-none hover:underline focus-visible:ring-2 focus-visible:ring-ring">
            Clear
          </button>
        </p>
      )}
      <BulkBar
        count={selected.size}
        onComplete={() => {
          for (const id of selected) {
            const t = byId.get(id)
            if (t && t.stage !== "done") actions.setDone(t, true)
          }
          setSelectedIds(new Set())
        }}
        onMove={(stage) => moveMany([...selected], stage)}
        onDelete={() => deleteIds([...selected])}
        onClear={() => setSelectedIds(new Set())}
      />
    </div>
  )
}
