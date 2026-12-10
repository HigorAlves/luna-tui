"use client"

import { Checkbox } from "@hardness/ui/components/checkbox"
import { Input } from "@hardness/ui/components/input"
import { Kbd } from "@hardness/ui/components/kbd"
import { cn } from "@hardness/ui/lib/utils"
import { Search } from "lucide-react"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import { type KeyboardEvent, useMemo, useState } from "react"
import { inDoneWindow, parseDisplay } from "../lib/display"
import {
  CATEGORIES,
  CATEGORY_TITLE,
  type FilterCategory,
  type FilterOption,
  categoryOptions,
  categoryValue,
  inViewAndText,
  optionCounts,
  parseFilterState,
  toggleValue,
  writeCategory,
} from "../lib/filters"
import type { Board } from "../types"
import { ProjectDot } from "./project-dot"

interface Row {
  category: FilterCategory
  option: FilterOption
}

const step = (i: number, by: number, count: number) => (count === 0 ? 0 : (((i + by) % count) + count) % count)

/**
 * The Filter menu (BoardFilterMenu.swift): a search over every option, the eight categories on a rail with their
 * values, and each category's options ticked several at once with live counts. Keys work from the search field: up
 * and down move, space or return tick, left and right change category while the field is empty.
 */
export function FilterMenu({ board, start = "project" }: { board: Board; start?: FilterCategory }) {
  const params = useSearchParams()
  const router = useRouter()
  const pathname = usePathname()
  const [category, setCategory] = useState<FilterCategory>(start)
  const [query, setQuery] = useState("")
  const [highlighted, setHighlighted] = useState(0)

  const state = parseFilterState(params, board)
  const doneShown = parseDisplay(new URLSearchParams(params.toString())).doneShown
  const paramsKey = params.toString()
  const counts = useMemo(() => {
    const pool = inViewAndText(board.tasks, state).filter((t) => inDoneWindow(t, doneShown))
    return optionCounts(pool, state.filters, board)
  }, [board, paramsKey]) // eslint-disable-line react-hooks/exhaustive-deps

  const needle = query.trim().toLowerCase()
  const rows: Row[] = needle
    ? CATEGORIES.flatMap((c) =>
        categoryOptions(board, c, state.filters[c])
          .filter((o) => o.title.toLowerCase().includes(needle) || CATEGORY_TITLE[c].toLowerCase().startsWith(needle))
          .map((option) => ({ category: c, option })),
      )
    : categoryOptions(board, category, state.filters[category]).map((option) => ({ category, option }))

  const write = (c: FilterCategory, values: string[]) => {
    const qs = writeCategory(params, board, c, values).toString()
    router.replace(qs ? `${pathname}?${qs}` : pathname, { scroll: false })
  }
  const toggle = (row: Row) => write(row.category, toggleValue(state.filters[row.category], row.option.id))
  const pick = (c: FilterCategory) => {
    setCategory(c)
    setQuery("")
    setHighlighted(0)
  }
  const move = (by: number) => pick(CATEGORIES[step(CATEGORIES.indexOf(category), by, CATEGORIES.length)] as FilterCategory)

  const onKeyDown = (e: KeyboardEvent<HTMLInputElement>) => {
    const empty = query === ""
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault()
      setHighlighted((h) => step(h, e.key === "ArrowDown" ? 1 : -1, rows.length))
    } else if ((e.key === "ArrowLeft" || e.key === "ArrowRight") && empty) {
      e.preventDefault()
      move(e.key === "ArrowRight" ? 1 : -1)
    } else if ((e.key === " " && empty) || e.key === "Enter") {
      e.preventDefault()
      const row = rows[highlighted]
      if (row) toggle(row)
    }
  }

  return (
    <div className="flex w-[520px] max-w-full flex-col text-sm">
      <div className="p-2.5">
        <div className="relative">
          <Search aria-hidden="true" className="pointer-events-none absolute top-1/2 left-2.5 size-3.5 -translate-y-1/2 text-muted-foreground" />
          <Input
            autoFocus
            aria-label="Filter by…"
            placeholder="Filter by…"
            value={query}
            className="h-[30px] pl-8 text-[12.5px]"
            onChange={(e) => {
              setQuery(e.target.value)
              setHighlighted(0)
            }}
            onKeyDown={onKeyDown}
          />
        </div>
      </div>
      <div className="flex h-[300px] border-y">
        <div className="flex w-[200px] shrink-0 flex-col gap-px overflow-y-auto bg-primary/[0.035] p-1.5">
          {CATEGORIES.map((c) => {
            const on = c === category && query === ""
            const project = c === "project" && state.filters.project.length === 1 ? board.projects.find((p) => p.id === state.filters.project[0]) : undefined
            return (
              <button
                key={c}
                type="button"
                aria-current={on || undefined}
                onClick={() => pick(c)}
                className={cn(
                  "flex items-center gap-2 rounded-md px-2 py-1.5 text-left text-[12.5px] outline-none focus-visible:ring-2 focus-visible:ring-ring",
                  on ? "bg-accent font-semibold text-primary" : "hover:bg-muted",
                )}
              >
                {project && <ProjectDot color={project.color} />}
                <span>{CATEGORY_TITLE[c]}</span>
                <span className={cn("ml-auto max-w-[80px] truncate text-[11px]", on ? "text-primary" : "text-muted-foreground")}>
                  {categoryValue(state.filters, c, board, true)}
                </span>
              </button>
            )
          })}
        </div>
        <div className="flex min-w-0 flex-1 flex-col gap-px overflow-y-auto py-1.5">
          {rows.length === 0 && <p className="p-2.5 text-xs text-muted-foreground">{query ? "No option matches." : "Nothing to filter by yet."}</p>}
          {rows.map((row, i) => {
            const on = state.filters[row.category].includes(row.option.id)
            const dim = row.category === "stage" && row.option.id === "done"
            return (
              <label
                key={`${row.category}:${row.option.id}`}
                onMouseEnter={() => setHighlighted(i)}
                className={cn("mx-1.5 flex cursor-pointer items-center gap-2.5 rounded-lg px-2.5 py-1.5 text-[13px]", i === highlighted && "bg-muted", dim && "text-muted-foreground")}
              >
                <Checkbox aria-label={row.option.title} checked={on} onCheckedChange={() => toggle(row)} />
                {row.option.color && <ProjectDot color={row.option.color} />}
                <span className="truncate">{row.option.title}</span>
                {query !== "" && <span className="text-[11px] text-muted-foreground/70">{CATEGORY_TITLE[row.category]}</span>}
                <span className="ml-auto text-[11px] tabular-nums text-muted-foreground">{counts[`${row.category}:${row.option.id}`] ?? 0}</span>
              </label>
            )
          })}
        </div>
      </div>
      <div className="flex items-center gap-3 px-3.5 py-2 text-[11px] text-muted-foreground">
        {[
          ["↑↓", "move"],
          ["space", "tick"],
          ["←→", "category"],
        ].map(([keys, label]) => (
          <span key={keys} className="flex items-center gap-1">
            <Kbd>{keys}</Kbd>
            {label}
          </span>
        ))}
        <span className="ml-auto">Counts are what's left with the rest applied</span>
      </div>
    </div>
  )
}
