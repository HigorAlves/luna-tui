"use client"

import { Popover, PopoverContent, PopoverTrigger } from "@hardness/ui/components/popover"
import { Kbd } from "@hardness/ui/components/kbd"
import { cn } from "@hardness/ui/lib/utils"
import { CheckIcon } from "lucide-react"
import { type KeyboardEvent, type ReactNode, useEffect, useRef, useState } from "react"

export interface ChipOption {
  value: string
  label: string
  icon?: ReactNode
  /** A single key that picks this option while the list is open (the canvas's number shortcuts). */
  shortcut?: string
}

export const chipClassName =
  "inline-flex h-[26px] shrink-0 items-center gap-1.5 rounded-sm border bg-card px-2 text-sm text-foreground outline-none transition-colors hover:bg-accent focus-visible:ring-3 focus-visible:ring-ring/50 data-[popup-open]:bg-accent"

/**
 * A chip that opens a list (canvas: Components → Menus). Arrow keys move, Enter picks, and an option's
 * `shortcut` picks it straight away. `children` renders extra content under the options and gets `close`.
 */
export function ChipPicker({
  label,
  valueLabel,
  value,
  options,
  onChange,
  icon,
  tone,
  ariaLabel,
  children,
}: {
  /** The chip's name for assistive tech, e.g. "Priority". */
  label: string
  /** What the chip reads, e.g. "High". */
  valueLabel: string
  value: string | null
  options: ChipOption[]
  onChange: (value: string) => void
  icon?: ReactNode
  tone?: "danger"
  /** Replaces the default `label: value` name, for a chip whose text says it all. */
  ariaLabel?: string
  children?: (close: () => void) => ReactNode
}) {
  const [open, setOpen] = useState(false)
  const close = () => setOpen(false)
  const pick = (v: string) => {
    onChange(v)
    close()
  }

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger
        render={<button type="button" />}
        aria-label={ariaLabel ?? `${label}: ${valueLabel}`}
        className={cn(chipClassName, tone === "danger" && "border-state-error/40 text-state-error-text")}
      >
        {icon}
        <span>{valueLabel}</span>
      </PopoverTrigger>
      <PopoverContent align="start" className="w-56 gap-0 rounded-xl p-1">
        <OptionList label={label} value={value} options={options} onPick={pick} />
        {children?.(close)}
      </PopoverContent>
    </Popover>
  )
}

function OptionList({
  label,
  value,
  options,
  onPick,
}: {
  label: string
  value: string | null
  options: ChipOption[]
  onPick: (value: string) => void
}) {
  const ref = useRef<HTMLDivElement>(null)

  useEffect(() => {
    const items = ref.current?.querySelectorAll<HTMLElement>('[role="option"]')
    const selected = ref.current?.querySelector<HTMLElement>('[aria-selected="true"]')
    // The popover moves focus to itself as it opens; this runs after it.
    const t = setTimeout(() => (selected ?? items?.[0])?.focus(), 0)
    return () => clearTimeout(t)
  }, [])

  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return
    const items = [...(ref.current?.querySelectorAll<HTMLElement>('[role="option"]') ?? [])]
    const at = items.indexOf(document.activeElement as HTMLElement)
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault()
      const next = e.key === "ArrowDown" ? (at + 1) % items.length : (at - 1 + items.length) % items.length
      items[next]?.focus()
      return
    }
    const byKey = options.find((o) => o.shortcut === e.key)
    if (byKey) {
      e.preventDefault()
      onPick(byKey.value)
    }
  }

  return (
    // biome-ignore lint/a11y/useSemanticElements: a listbox of buttons, so each row stays a real button
    <div ref={ref} role="listbox" aria-label={label} onKeyDown={onKeyDown} className="flex flex-col gap-px">
      {options.map((o) => {
        const selected = o.value === value
        return (
          // biome-ignore lint/a11y/useSemanticElements: see above
          <button
            key={o.value}
            type="button"
            role="option"
            aria-selected={selected}
            onClick={() => onPick(o.value)}
            className="flex h-8 w-full items-center gap-2 rounded-md px-2 text-left text-sm outline-none hover:bg-accent focus-visible:bg-accent focus-visible:ring-2 focus-visible:ring-ring/50"
          >
            {o.icon}
            <span className="flex-1 truncate">{o.label}</span>
            {selected && <CheckIcon aria-hidden="true" className="size-3.5 text-primary" />}
            {o.shortcut && <Kbd aria-hidden="true">{o.shortcut}</Kbd>}
          </button>
        )
      })}
    </div>
  )
}
