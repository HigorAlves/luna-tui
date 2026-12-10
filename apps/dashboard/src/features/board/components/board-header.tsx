"use client"

import { Popover, PopoverContent, PopoverTrigger } from "@hardness/ui/components/popover"
import { SegmentGroup, SegmentGroupItem, SegmentGroupItemText } from "@hardness/ui/components/segment-group"
import { Switch } from "@hardness/ui/components/switch"
import { Checkbox } from "@hardness/ui/components/checkbox"
import { Tooltip, TooltipContent, TooltipTrigger } from "@hardness/ui/components/tooltip"
import { cn } from "@hardness/ui/lib/utils"
import { ListFilter, Plus, SlidersHorizontal } from "lucide-react"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import type { ReactNode } from "react"
import { activeFilterCount, filterTasks, parseBoardParams, toggleFilterValue, writeFilters, type TaskFilters } from "../lib/filters"
import { boardSummary } from "../lib/stages"
import type { Board, Priority, TaskType } from "../types"
import { PRIORITY_LABEL } from "./priority-icon"
import { ProjectDot } from "./project-dot"

const TOOL = "inline-flex h-[26px] items-center gap-1.5 rounded-sm px-2.5 text-sm outline-none hover:bg-muted focus-visible:ring-2 focus-visible:ring-ring aria-expanded:bg-muted"
const PRIORITIES: Priority[] = ["urgent", "high", "medium", "low", "none"]
const TYPES: { id: TaskType; label: string }[] = [
  { id: "bug", label: "Bug" },
  { id: "feature", label: "Feature" },
  { id: "task", label: "Task" },
  { id: "chore", label: "Chore" },
]

function Category({ label, children }: { label: string; children: ReactNode }) {
  return (
    <fieldset className="flex min-w-0 flex-col gap-1">
      <legend className="px-0 pb-1 text-xs font-semibold text-muted-foreground">{label}</legend>
      {children}
    </fieldset>
  )
}

function Choice({ checked, onChange, children }: { checked: boolean; onChange: () => void; children: ReactNode }) {
  return (
    <label className="flex cursor-pointer items-center gap-2 rounded-xs px-1 py-0.5 text-sm hover:bg-muted">
      <Checkbox checked={checked} onCheckedChange={onChange} />
      {children}
    </label>
  )
}

/** The view's name, its summary, Board | Today, Filter, Display and New task (canvas: the board header). */
export function BoardHeader({ board, onNewTask }: { board: Board; onNewTask: () => void }) {
  const params = useSearchParams()
  const router = useRouter()
  const pathname = usePathname()
  const { view, filters } = parseBoardParams(params)
  const viewName = board.views.find((v) => v.id === view)?.name ?? "Everything"
  const shown = filterTasks(board.tasks, view, filters)
  const count = activeFilterCount(filters)
  const doneOpen = params.get("done") === "1"

  const replace = (next: URLSearchParams) => {
    const qs = next.toString()
    router.replace(qs ? `${pathname}?${qs}` : pathname, { scroll: false })
  }
  const setFilters = (next: TaskFilters) => replace(writeFilters(new URLSearchParams(params.toString()), next))
  const setDone = (open: boolean) => {
    const next = new URLSearchParams(params.toString())
    if (open) next.set("done", "1")
    else next.delete("done")
    replace(next)
  }

  return (
    <header className="flex min-h-12 flex-wrap items-center gap-3">
      <div className="min-w-0">
        <h2 className="truncate text-base font-semibold leading-tight">{viewName}</h2>
        <p className="text-xs text-muted-foreground">{boardSummary(shown)}</p>
      </div>
      <div className="flex-1" />

      <SegmentGroup defaultValue="board" aria-label="Layout" className="gap-0 rounded-md bg-muted p-0.5 text-sm">
        <SegmentGroupItem value="board" className="h-[22px] rounded-sm px-2.5 font-semibold">
          <SegmentGroupItemText>Board</SegmentGroupItemText>
        </SegmentGroupItem>
        <Tooltip>
          <TooltipTrigger render={<span tabIndex={0} className="inline-flex rounded-sm outline-none focus-visible:ring-2 focus-visible:ring-ring" />}>
            <SegmentGroupItem value="today" disabled className="h-[22px] rounded-sm px-2.5">
              <SegmentGroupItemText>Today</SegmentGroupItemText>
            </SegmentGroupItem>
          </TooltipTrigger>
          <TooltipContent>Coming later</TooltipContent>
        </Tooltip>
      </SegmentGroup>

      <Popover>
        <PopoverTrigger render={<button type="button" />} className={cn(TOOL, count > 0 && "text-primary")}>
          <ListFilter aria-hidden="true" className="size-3.5" />
          Filter{count > 0 && <span className="rounded-xs bg-accent px-1 text-xs font-semibold">{count}</span>}
        </PopoverTrigger>
        <PopoverContent align="end" className="w-64 gap-3 rounded-lg p-3">
          <Category label="Project">
            {board.projects.map((p) => (
              <Choice key={p.id} checked={filters.projects.includes(p.id)} onChange={() => setFilters({ ...filters, projects: toggleFilterValue(filters.projects, p.id) })}>
                <ProjectDot color={p.color} />
                {p.name}
              </Choice>
            ))}
          </Category>
          <Category label="Priority">
            {PRIORITIES.map((p) => (
              <Choice key={p} checked={filters.priorities.includes(p)} onChange={() => setFilters({ ...filters, priorities: toggleFilterValue(filters.priorities, p) })}>
                {PRIORITY_LABEL[p]}
              </Choice>
            ))}
          </Category>
          <Category label="Type">
            {TYPES.map((t) => (
              <Choice key={t.id} checked={filters.types.includes(t.id)} onChange={() => setFilters({ ...filters, types: toggleFilterValue(filters.types, t.id) })}>
                {t.label}
              </Choice>
            ))}
          </Category>
          {count > 0 && (
            <button type="button" className="self-start text-xs text-link outline-none hover:underline focus-visible:ring-2 focus-visible:ring-ring" onClick={() => setFilters({ projects: [], priorities: [], types: [] })}>
              Clear filters
            </button>
          )}
        </PopoverContent>
      </Popover>

      <Popover>
        <PopoverTrigger render={<button type="button" />} className={TOOL}>
          <SlidersHorizontal aria-hidden="true" className="size-3.5" />
          Display
        </PopoverTrigger>
        <PopoverContent align="end" className="w-60 p-3">
          <label className="flex items-center justify-between gap-3 text-sm">
            Show Done expanded
            <Switch size="sm" checked={doneOpen} onCheckedChange={(v: boolean) => setDone(v)} />
          </label>
        </PopoverContent>
      </Popover>

      <button
        type="button"
        onClick={onNewTask}
        className="inline-flex h-[26px] items-center gap-1.5 rounded-sm bg-primary px-2.5 text-sm font-semibold text-primary-foreground outline-none hover:bg-primary/85 focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-1"
      >
        <Plus aria-hidden="true" className="size-3.5" />
        New task
      </button>
    </header>
  )
}
