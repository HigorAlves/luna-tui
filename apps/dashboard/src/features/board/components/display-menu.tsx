"use client"

import { SegmentGroup, SegmentGroupItem, SegmentGroupItemText } from "@hardness/ui/components/segment-group"
import { Switch } from "@hardness/ui/components/switch"
import { cn } from "@hardness/ui/lib/utils"
import { ChevronDown, ChevronRight, LayoutList, Columns3 } from "lucide-react"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import { useState } from "react"
import {
  CARD_PROPERTIES,
  DONE_SHOWN_LABEL,
  GROUP_BY_LABEL,
  ORDER_LABEL,
  type CardProperty,
  type DisplaySettings,
  type DoneShown,
  type GroupBy,
  type Layout,
  type Order,
  parseDisplay,
  writeDisplay,
} from "../lib/display"

type RowKey = "group" | "order" | "done"

/** One choice row: the title and its value; open, it lists the choices as a radio group. */
function ChoiceRow<T extends string>({
  title,
  labels,
  value,
  open,
  onToggle,
  onPick,
}: {
  title: string
  labels: Record<T, string>
  value: T
  open: boolean
  onToggle: () => void
  onPick: (value: T) => void
}) {
  const Chevron = open ? ChevronDown : ChevronRight
  return (
    <div>
      <button
        type="button"
        aria-expanded={open}
        onClick={onToggle}
        className="flex w-full items-center gap-2 px-3.5 py-1.5 text-left text-[12.5px] outline-none hover:bg-muted focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
      >
        {title}
        <span className={cn("ml-auto flex items-center gap-1 text-xs", open ? "text-primary" : "text-muted-foreground")}>
          {labels[value]}
          <Chevron aria-hidden="true" className="size-3" />
        </span>
      </button>
      {open && (
        <div role="radiogroup" aria-label={title} className="flex flex-col gap-px px-2 pb-1">
          {(Object.keys(labels) as T[]).map((id) => (
            <button
              key={id}
              type="button"
              role="radio"
              aria-checked={id === value}
              onClick={() => onPick(id)}
              className={cn(
                "rounded-md px-2.5 py-1 text-left text-[12.5px] outline-none focus-visible:ring-2 focus-visible:ring-ring",
                id === value ? "bg-accent font-semibold text-primary" : "hover:bg-muted",
              )}
            >
              {labels[id]}
            </button>
          ))}
        </div>
      )}
    </div>
  )
}

/**
 * The Display menu (BoardDisplayMenu.swift), 340 wide: Board | List, Group by, Order, Done shown, the Runs and Cost
 * switches and the "On cards" chips. Every choice is written to the URL (`writeDisplay`); the defaults leave it.
 */
export function DisplayMenu() {
  const params = useSearchParams()
  const router = useRouter()
  const pathname = usePathname()
  const [open, setOpen] = useState<RowKey | null>(null)
  const display = parseDisplay(new URLSearchParams(params.toString()))

  const write = (patch: Partial<DisplaySettings>) => {
    const qs = writeDisplay(new URLSearchParams(params.toString()), { ...display, ...patch }).toString()
    router.replace(qs ? `${pathname}?${qs}` : pathname, { scroll: false })
  }
  const toggleRow = (key: RowKey) => setOpen(open === key ? null : key)
  const toggleCard = (id: CardProperty) => write({ onCards: display.onCards.includes(id) ? display.onCards.filter((c) => c !== id) : [...display.onCards, id] })

  return (
    <div className="flex w-[340px] max-w-full flex-col py-2.5 text-sm">
      <div className="px-3 pb-1.5">
        <SegmentGroup
          aria-label="Layout"
          value={display.layout}
          onValueChange={({ value }) => value && write({ layout: value as Layout })}
          className="w-full gap-0 rounded-md bg-muted p-0.5 text-[12.5px]"
        >
          <SegmentGroupItem value="board" className="h-6 flex-1 rounded-sm font-semibold">
            <SegmentGroupItemText className="flex items-center justify-center gap-1.5">
              <Columns3 aria-hidden="true" className="size-3.5" />
              Board
            </SegmentGroupItemText>
          </SegmentGroupItem>
          <SegmentGroupItem value="list" className="h-6 flex-1 rounded-sm font-semibold">
            <SegmentGroupItemText className="flex items-center justify-center gap-1.5">
              <LayoutList aria-hidden="true" className="size-3.5" />
              List
            </SegmentGroupItemText>
          </SegmentGroupItem>
        </SegmentGroup>
      </div>
      <ChoiceRow<GroupBy> title="Group by" labels={GROUP_BY_LABEL} value={display.groupBy} open={open === "group"} onToggle={() => toggleRow("group")} onPick={(groupBy) => write({ groupBy })} />
      <ChoiceRow<Order> title="Order" labels={ORDER_LABEL} value={display.order} open={open === "order"} onToggle={() => toggleRow("order")} onPick={(order) => write({ order })} />
      <ChoiceRow<DoneShown> title="Done shown" labels={DONE_SHOWN_LABEL} value={display.doneShown} open={open === "done"} onToggle={() => toggleRow("done")} onPick={(doneShown) => write({ doneShown })} />
      <hr className="mx-3.5 my-1 border-border" />
      <label className="flex items-center justify-between gap-3 px-3.5 py-1.5 text-[12.5px]">
        Runs on cards
        <Switch size="sm" checked={display.runsOnCards} onCheckedChange={(v: boolean) => write({ runsOnCards: v })} />
      </label>
      <label className="flex items-center justify-between gap-3 px-3.5 py-1.5 text-[12.5px]">
        Cost
        <Switch size="sm" checked={display.cost} onCheckedChange={(v: boolean) => write({ cost: v })} />
      </label>
      <hr className="mx-3.5 my-1 border-border" />
      <p className="px-3.5 pt-1.5 pb-1 text-[11px] font-semibold text-muted-foreground">On cards</p>
      <div className="flex flex-wrap gap-[5px] px-3.5 pb-1">
        {CARD_PROPERTIES.map((p) => {
          const on = display.onCards.includes(p.id)
          return (
            <button
              key={p.id}
              type="button"
              aria-pressed={on}
              onClick={() => toggleCard(p.id)}
              className={cn(
                "h-6 rounded-md px-2 text-[11.5px] outline-none focus-visible:ring-2 focus-visible:ring-ring",
                on ? "bg-accent font-semibold text-primary" : "bg-muted text-muted-foreground hover:text-foreground",
              )}
            >
              {p.label}
            </button>
          )
        })}
      </div>
    </div>
  )
}
