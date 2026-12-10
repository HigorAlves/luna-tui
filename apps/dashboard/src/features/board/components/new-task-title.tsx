"use client"

import { parseQuickCapture } from "../lib/quick-capture"

/** Splits the title into words and spaces, marking the words that are quick-capture tokens. */
export function titleParts(value: string) {
  return value.split(/(\s+)/).map((text) => ({
    text,
    token: text.trim() !== "" && parseQuickCapture(text).title === "",
  }))
}

/**
 * The title input. Tokens (`#label @project =45m !1 tomorrow`) are drawn in the accent colour: the real input's text
 * is transparent and a mirror behind it paints the words, so the caret and selection stay native.
 */
export function NewTaskTitle({ value, onChange, autoFocus }: { value: string; onChange: (v: string) => void; autoFocus?: boolean }) {
  return (
    <div className="relative">
      <div
        aria-hidden="true"
        className="pointer-events-none absolute inset-0 overflow-hidden whitespace-pre font-heading text-xl leading-[1.3] font-medium"
      >
        {value === "" ? (
          <span className="text-muted-foreground">Task title</span>
        ) : (
          titleParts(value).map((p, i) => (
            // biome-ignore lint/suspicious/noArrayIndexKey: positional text parts
            <span key={i} className={p.token ? "rounded-xs bg-accent text-primary" : "text-foreground"}>
              {p.text}
            </span>
          ))
        )}
      </div>
      <input
        aria-label="Title"
        autoFocus={autoFocus}
        autoComplete="off"
        spellCheck={false}
        value={value}
        onChange={(e) => onChange(e.target.value)}
        className="relative block w-full bg-transparent font-heading text-xl leading-[1.3] font-medium text-transparent caret-foreground outline-none selection:bg-primary/25"
      />
    </div>
  )
}
