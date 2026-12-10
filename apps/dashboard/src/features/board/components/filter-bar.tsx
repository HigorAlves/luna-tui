"use client"

import { Input } from "@hardness/ui/components/input"
import { Popover, PopoverContent, PopoverTrigger } from "@hardness/ui/components/popover"
import { cn } from "@hardness/ui/lib/utils"
import { Plus, X } from "lucide-react"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import { type FormEvent, useId, useState } from "react"
import { useSaveView } from "../hooks/use-board"
import {
  type FilterToken,
  clearFilters,
  filterTokens,
  isFiltering,
  parseFilterState,
  removeSearch,
  removeView,
  viewQuery,
  writeCategory,
} from "../lib/filters"
import type { Board } from "../types"
import { FilterMenu } from "./filter-menu"
import { ProjectDot } from "./project-dot"

const RESERVED = ["Everything", "Agents working", "Due soon", "Waiting on you"]
const QUIET = "inline-flex h-[26px] items-center gap-1 rounded-md px-2.5 text-xs outline-none hover:bg-muted focus-visible:ring-2 focus-visible:ring-ring"

/** key | value | ×, as the Luna UI Study's Filters page draws a token. The value opens that category's menu. */
function Token({ token, board, onRemove }: { token: FilterToken; board: Board; onRemove: () => void }) {
  const value = (
    <span className="flex items-center gap-1.5">
      {token.color && <ProjectDot color={token.color} />}
      <span className="font-semibold">{token.value}</span>
    </span>
  )
  const valueClass = "flex h-full items-center px-2 outline-none hover:bg-muted focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
  return (
    <span className="inline-flex h-[26px] items-stretch overflow-hidden rounded-md border bg-card text-xs">
      <span className="flex items-center px-2 text-muted-foreground">{token.key}</span>
      <span className="border-l" />
      {token.kind === "search" ? (
        <span className="flex items-center px-2">{value}</span>
      ) : (
        <Popover>
          <PopoverTrigger render={<button type="button" aria-label={`Change ${token.key.toLowerCase()}`} className={valueClass} />}>{value}</PopoverTrigger>
          <PopoverContent align="start" className="w-auto p-0">
            <FilterMenu board={board} start={token.category} />
          </PopoverContent>
        </Popover>
      )}
      <span className="border-l" />
      <button
        type="button"
        aria-label={`Remove ${token.key}`}
        title={token.kind === "view" ? "Back to Everything" : "Remove this filter"}
        onClick={onRemove}
        className="flex items-center px-1.5 text-muted-foreground outline-none hover:bg-muted focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
      >
        <X aria-hidden="true" className="size-3" />
      </button>
    </span>
  )
}

function SaveViewForm({ board, onSaved }: { board: Board; onSaved: (viewId: string) => void }) {
  const params = useSearchParams()
  const save = useSaveView()
  const [name, setName] = useState("")
  const nameId = useId()
  const state = parseFilterState(params, board)
  const trimmed = name.trim()
  const taken = [...RESERVED, ...board.views.map((v) => v.name)].some((n) => n.toLowerCase() === trimmed.toLowerCase())
  const canSave = trimmed !== "" && !taken && !save.isPending

  const submit = async (e: FormEvent) => {
    e.preventDefault()
    if (!canSave) return
    try {
      const view = await save.mutateAsync({ name: trimmed, query: viewQuery(state) })
      onSaved(view.id)
    } catch {
      // The error is shown from save.error.
    }
  }

  return (
    <form onSubmit={submit} className="flex flex-col gap-2.5">
      <label htmlFor={nameId} className="text-[11px] font-semibold text-muted-foreground">
        Name
      </label>
      <Input id={nameId} autoFocus placeholder="My view" value={name} onChange={(e) => setName(e.target.value)} />
      <div className="flex flex-wrap gap-1">
        {filterTokens(state, board).map((t) => (
          <span key={t.key} className="inline-flex h-[22px] items-center gap-1 rounded-md border bg-card px-2 text-[11px]">
            <span className="text-muted-foreground">{t.key}</span>
            <span className="font-semibold">{t.value}</span>
          </span>
        ))}
      </div>
      <div className="flex items-center justify-between gap-2">
        <p role={taken || save.error ? "alert" : undefined} className={cn("text-xs", taken || save.error ? "text-state-approval-text" : "text-muted-foreground")}>
          {taken ? "The sidebar has a view by that name" : save.error ? save.error.message : "Lands in the sidebar under Views"}
        </p>
        <button
          type="submit"
          disabled={!canSave}
          className="h-[26px] rounded-md bg-primary px-3 text-xs font-semibold text-primary-foreground outline-none hover:bg-primary/85 focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-1 disabled:opacity-50"
        >
          Save
        </button>
      </div>
    </form>
  )
}

/**
 * The filter bar (BoardFilterBar): under the header while anything filters. A token per category, "+ Filter", then
 * "Save as view" and "Clear". Renders nothing when nothing filters.
 */
export function FilterBar({ board }: { board: Board }) {
  const params = useSearchParams()
  const router = useRouter()
  const pathname = usePathname()
  const [saving, setSaving] = useState(false)
  const state = parseFilterState(params, board)
  if (!isFiltering(state)) return null

  const go = (next: URLSearchParams) => {
    const qs = next.toString()
    router.replace(qs ? `${pathname}?${qs}` : pathname, { scroll: false })
  }
  const remove = (t: FilterToken) => go(t.kind === "view" ? removeView(params) : t.kind === "search" ? removeSearch(params) : writeCategory(params, board, t.category!, []))
  const saved = (viewId: string) => {
    setSaving(false)
    const next = clearFilters(params)
    next.set("view", viewId)
    go(next)
  }

  return (
    <div role="group" aria-label="Active filters" className="flex flex-wrap items-center gap-2 rounded-lg border bg-card px-3 py-2">
      {filterTokens(state, board).map((t) => (
        <Token key={`${t.kind}:${t.key}`} token={t} board={board} onRemove={() => remove(t)} />
      ))}
      {!state.view ? (
        <Popover>
          <PopoverTrigger render={<button type="button" aria-label="+ Filter" className={cn(QUIET, "text-muted-foreground")} />}>
            <Plus aria-hidden="true" className="size-3" />
            Filter
          </PopoverTrigger>
          <PopoverContent align="start" className="w-auto p-0">
            <FilterMenu board={board} start={filterTokens(state, board).find((t) => t.category)?.category} />
          </PopoverContent>
        </Popover>
      ) : null}
      <div className="flex-1" />
      {!state.view && (
        <Popover open={saving} onOpenChange={setSaving}>
          <PopoverTrigger render={<button type="button" title="Keep these filters as a view in the sidebar" className={cn(QUIET, "text-primary")} />}>Save as view</PopoverTrigger>
          <PopoverContent align="end" className="w-[300px] p-3">
            <SaveViewForm board={board} onSaved={saved} />
          </PopoverContent>
        </Popover>
      )}
      <button type="button" onClick={() => go(clearFilters(params))} className={cn(QUIET, "text-muted-foreground")}>
        Clear
      </button>
    </div>
  )
}
