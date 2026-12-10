"use client"

import { Popover, PopoverContent, PopoverTrigger } from "@hardness/ui/components/popover"
import { SegmentGroup, SegmentGroupItem, SegmentGroupItemText } from "@hardness/ui/components/segment-group"
import { Kbd } from "@hardness/ui/components/kbd"
import { Tooltip, TooltipContent, TooltipTrigger } from "@hardness/ui/components/tooltip"
import { cn } from "@hardness/ui/lib/utils"
import { ListFilter, Plus, SlidersHorizontal } from "lucide-react"
import { useSearchParams } from "next/navigation"
import { activeCategories, parseFilterState, summaryFor, titleFor, waitingOnYou } from "../lib/filters"
import type { Board, Task } from "../types"
import { DisplayMenu } from "./display-menu"
import { FilterMenu } from "./filter-menu"

const TOOL =
  "inline-flex h-[26px] items-center gap-1.5 rounded-md border bg-card px-2.5 text-[12.5px] outline-none hover:bg-muted focus-visible:ring-2 focus-visible:ring-ring aria-expanded:bg-muted"

/** A segment that is not on the web yet: dimmed, with a tooltip. The wrapper takes the hover and the focus. */
function LaterSegment({ value, children }: { value: string; children: React.ReactNode }) {
  return (
    <Tooltip>
      <TooltipTrigger render={<span tabIndex={0} className="inline-flex rounded-sm outline-none focus-visible:ring-2 focus-visible:ring-ring" />}>
        <SegmentGroupItem value={value} disabled className="h-[22px] rounded-sm px-2.5">
          {children}
        </SegmentGroupItem>
      </TooltipTrigger>
      <TooltipContent>Coming later</TooltipContent>
    </Tooltip>
  )
}

/**
 * The board's header band (BoardView.swift header): the view's name and its summary, Board | Today | Inbox, Filter
 * with the count of active categories, Display and New task. Today and Inbox wait for the web; the Inbox badge
 * already counts what waits on you.
 */
export function BoardHeader({ board, tasks, onNewTask }: { board: Board; tasks: Task[]; onNewTask: () => void }) {
  const params = useSearchParams()
  const state = parseFilterState(params, board)
  const count = activeCategories(state.filters).length
  const inbox = waitingOnYou(board)

  return (
    <header className="flex min-h-14 flex-wrap items-center gap-2 border-b pb-2">
      <div className="min-w-0">
        <h2 className="truncate text-[13px] font-semibold leading-tight">{titleFor(state, board)}</h2>
        <p className="text-[11px] text-muted-foreground">{summaryFor(state, board, tasks)}</p>
      </div>
      <div className="flex-1" />

      <SegmentGroup value="board" aria-label="Band" className="gap-0 rounded-md bg-muted p-0.5 text-[12.5px]">
        <SegmentGroupItem value="board" className="h-[22px] rounded-sm px-2.5 font-semibold">
          <SegmentGroupItemText>Board</SegmentGroupItemText>
        </SegmentGroupItem>
        <LaterSegment value="today">
          <SegmentGroupItemText>Today</SegmentGroupItemText>
        </LaterSegment>
        <LaterSegment value="inbox">
          <SegmentGroupItemText className="flex items-center gap-1.5">
            Inbox
            {inbox > 0 && <span className="rounded-full bg-state-approval/15 px-1.5 text-[10.5px] font-bold tabular-nums text-state-approval-text">{inbox}</span>}
          </SegmentGroupItemText>
        </LaterSegment>
      </SegmentGroup>

      <Popover>
        <PopoverTrigger render={<button type="button" title="Project, stage, type, priority, label, agent, runs, due" aria-label={count > 0 ? `Filter, ${count} active` : "Filter"} />} className={cn(TOOL, count > 0 && "text-primary")}>
          <ListFilter aria-hidden="true" className="size-3.5" />
          Filter
          {count > 0 && <span className="h-4 rounded-full bg-primary px-1.5 text-[10.5px] font-bold leading-4 tabular-nums text-primary-foreground">{count}</span>}
        </PopoverTrigger>
        <PopoverContent align="end" className="w-auto p-0">
          <FilterMenu board={board} start={activeCategories(state.filters)[0]} />
        </PopoverContent>
      </Popover>

      <Popover>
        <PopoverTrigger render={<button type="button" title="Layout, grouping, order, what cards show" />} className={TOOL}>
          <SlidersHorizontal aria-hidden="true" className="size-3.5" />
          Display
        </PopoverTrigger>
        <PopoverContent align="end" className="w-auto p-0">
          <DisplayMenu />
        </PopoverContent>
      </Popover>

      <Tooltip>
        <TooltipTrigger
          render={
            <button
              type="button"
              onClick={onNewTask}
              className="inline-flex h-[26px] items-center gap-1.5 rounded-md bg-primary px-2.5 text-[12.5px] font-semibold text-primary-foreground outline-none hover:bg-primary/85 focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-1"
            />
          }
        >
          <Plus aria-hidden="true" className="size-3.5" />
          New task
        </TooltipTrigger>
        <TooltipContent className="flex items-center gap-2">
          New task, into Intake
          <Kbd>⌘N</Kbd>
        </TooltipContent>
      </Tooltip>
    </header>
  )
}
