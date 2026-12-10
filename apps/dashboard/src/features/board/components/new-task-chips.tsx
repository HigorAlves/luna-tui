"use client"

import { Popover, PopoverContent, PopoverTrigger } from "@hardness/ui/components/popover"
import { CalendarIcon, ClockIcon, PlusIcon, TagIcon, XIcon } from "lucide-react"
import { useState } from "react"
import type { Priority, Project, TaskType } from "../types"
import { ChipPicker, type ChipOption, chipClassName } from "./chip-picker"
import { PRIORITY_LABEL, PriorityIcon } from "./priority-icon"
import { ProjectDot } from "./project-dot"

export const PRIORITY_ORDER: { value: Priority; shortcut: string }[] = [
  { value: "urgent", shortcut: "1" },
  { value: "high", shortcut: "2" },
  { value: "medium", shortcut: "3" },
  { value: "low", shortcut: "4" },
  { value: "none", shortcut: "0" },
]

const TYPE_LABEL: Record<TaskType, string> = { bug: "Bug", feature: "Feature", task: "Task", chore: "Chore" }
const ESTIMATES = ["15m", "30m", "1h", "2h", "3h", "4h", "1d"]

export const isoDate = (d: Date) =>
  `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`
const addDays = (n: number) => {
  const d = new Date()
  d.setDate(d.getDate() + n)
  return isoDate(d)
}

/** "3h" for 180, "45m" for 45. */
export function formatEstimate(minutes: number) {
  return minutes % 60 === 0 ? `${minutes / 60}h` : `${minutes}m`
}

function dayLabel(iso: string) {
  if (iso === addDays(0)) return "Today"
  if (iso === addDays(1)) return "Tomorrow"
  const [y, m, d] = iso.split("-").map(Number)
  return new Date(y, m - 1, d).toLocaleDateString("en", { weekday: "short", day: "numeric", month: "short" })
}

export function PriorityChip({ value, onChange }: { value: Priority; onChange: (v: Priority) => void }) {
  const options: ChipOption[] = PRIORITY_ORDER.map((p) => ({
    value: p.value,
    label: PRIORITY_LABEL[p.value],
    shortcut: p.shortcut,
    icon: <PriorityIcon priority={p.value} />,
  }))
  return (
    <ChipPicker
      label="Priority"
      valueLabel={PRIORITY_LABEL[value]}
      value={value}
      options={options}
      icon={<PriorityIcon priority={value} />}
      onChange={(v) => onChange(v as Priority)}
    />
  )
}

export function ProjectChip({ projects, value, onChange }: { projects: Project[]; value: string | null; onChange: (v: string | null) => void }) {
  const current = projects.find((p) => p.id === value)
  const options: ChipOption[] = [
    { value: "", label: "No project" },
    ...projects.map((p) => ({ value: p.id, label: p.name, icon: <ProjectDot color={p.color} /> })),
  ]
  return (
    <ChipPicker
      label="Project"
      valueLabel={current?.name ?? "No project"}
      value={value ?? ""}
      options={options}
      icon={current ? <ProjectDot color={current.color} /> : undefined}
      onChange={(v) => onChange(v || null)}
    />
  )
}

export function TypeChip({ value, onChange }: { value: TaskType; onChange: (v: TaskType) => void }) {
  const options = (Object.keys(TYPE_LABEL) as TaskType[]).map((t) => ({ value: t, label: TYPE_LABEL[t] }))
  return <ChipPicker label="Type" valueLabel={TYPE_LABEL[value]} value={value} options={options} onChange={(v) => onChange(v as TaskType)} />
}

export function EstimateChip({ value, onChange }: { value: string | null; onChange: (v: string | null) => void }) {
  const list = value && !ESTIMATES.includes(value) ? [value, ...ESTIMATES] : ESTIMATES
  const options: ChipOption[] = [{ value: "", label: "No estimate" }, ...list.map((e) => ({ value: e, label: e }))]
  return (
    <ChipPicker
      label="Estimate"
      valueLabel={value ?? "Estimate"}
      value={value ?? ""}
      options={options}
      icon={<ClockIcon aria-hidden="true" className="size-3.5 text-muted-foreground" />}
      onChange={(v) => onChange(v || null)}
    />
  )
}

/** Planned and Due: Today, Tomorrow, or a day from the date field. */
export function DayChip({
  label,
  empty,
  value,
  onChange,
  tone,
}: {
  label: "Planned" | "Due"
  empty: string
  value: string | null
  onChange: (v: string | null) => void
  tone?: "danger"
}) {
  const options: ChipOption[] = [
    { value: "", label: empty },
    { value: addDays(0), label: "Today" },
    { value: addDays(1), label: "Tomorrow" },
  ]
  return (
    <ChipPicker
      label={label}
      valueLabel={value ? dayLabel(value) : empty}
      value={value ?? ""}
      options={options}
      tone={tone}
      icon={<CalendarIcon aria-hidden="true" className="size-3.5 text-muted-foreground" />}
      onChange={(v) => onChange(v || null)}
    >
      {(close) => (
        <label className="mt-1 flex items-center gap-2 border-t px-2 pt-2 pb-1 text-xs text-muted-foreground">
          A day
          <input
            type="date"
            aria-label={`${label}: pick a day`}
            value={value ?? ""}
            onChange={(e) => {
              onChange(e.target.value || null)
              if (e.target.value) close()
            }}
            className="h-7 flex-1 rounded-xs border bg-transparent px-1 text-xs text-foreground outline-none focus-visible:ring-2 focus-visible:ring-ring/50"
          />
        </label>
      )}
    </ChipPicker>
  )
}

/** The task's labels as removable tags, and a "+" that adds one by name. */
export function LabelsChips({ value, onChange }: { value: string[]; onChange: (v: string[]) => void }) {
  const [open, setOpen] = useState(false)
  const [draft, setDraft] = useState("")
  const add = () => {
    const name = draft.trim().replace(/^#/, "").replace(/\s+/g, "-")
    if (name && !value.includes(name)) onChange([...value, name])
    setDraft("")
  }
  return (
    <>
      {value.map((l) => (
        <span key={l} className="inline-flex h-[26px] items-center gap-1 rounded-sm border bg-card pr-1 pl-2 text-sm">
          <TagIcon aria-hidden="true" className="size-3 text-muted-foreground" />
          {l}
          <button
            type="button"
            aria-label={`Remove label ${l}`}
            onClick={() => onChange(value.filter((x) => x !== l))}
            className="rounded-xs p-0.5 text-muted-foreground outline-none hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring/50"
          >
            <XIcon aria-hidden="true" className="size-3" />
          </button>
        </span>
      ))}
      <Popover open={open} onOpenChange={setOpen}>
        <PopoverTrigger render={<button type="button" />} aria-label="Add label" className={chipClassName}>
          <PlusIcon aria-hidden="true" className="size-3.5" />
          {value.length === 0 && <span>Labels</span>}
        </PopoverTrigger>
        <PopoverContent align="start" className="w-56 rounded-xl p-2">
          <input
            aria-label="Label name"
            placeholder="Label name, then Enter"
            autoFocus
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter") {
                e.preventDefault()
                e.stopPropagation()
                add()
                setOpen(false)
              }
            }}
            className="h-8 w-full rounded-md border bg-transparent px-2 text-sm outline-none focus-visible:ring-2 focus-visible:ring-ring/50"
          />
        </PopoverContent>
      </Popover>
    </>
  )
}
