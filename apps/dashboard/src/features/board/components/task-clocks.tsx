"use client"

import { Button } from "@hardness/ui/components/button"
import { cn } from "@hardness/ui/lib/utils"
import { Pause, Play, Scan, Square, Timer } from "lucide-react"
import { useEffect, useState } from "react"
import type { Task } from "../types"
import { usd } from "./task-run-strip"

type Tone = "plain" | "warn" | "over"

const TONE_FILL: Record<Tone, string> = { plain: "bg-primary", warn: "bg-state-approval", over: "bg-state-error" }
const TONE_INK: Record<Tone, string> = { plain: "", warn: "text-state-approval-text", over: "text-state-error-text" }

const UNIT_MIN = { d: 24 * 60, h: 60, m: 1 } as const

/** "1d 1h" → minutes. */
export function minutes(span: string): number {
  let total = 0
  for (const [, n, u] of span.matchAll(/(\d+)\s*([dhm])/g)) total += Number(n) * UNIT_MIN[u as keyof typeof UNIT_MIN]
  return total
}

/** The mock's "52m of 1h" as the notch's "52m / 1h", with how full the bar is. "over by 10m" is full; anything else is empty. */
export function readClock(value: string, over?: boolean): { text: string; fraction: number; tone: Tone } {
  const m = /^(.+?) of (.+)$/.exec(value)
  if (m) {
    const f = minutes(m[2]) > 0 ? minutes(m[1]) / minutes(m[2]) : 0
    return { text: `${m[1]} / ${m[2]}`, fraction: f, tone: over || f >= 1 ? "over" : f >= 0.8 ? "warn" : "plain" }
  }
  if (/^over by/i.test(value)) return { text: value, fraction: 1, tone: "over" }
  return { text: value, fraction: 0, tone: over ? "over" : "plain" }
}

/** A 6px bar on a faint track, with ticks at 80 and 90% for a budget. */
export function ClockBar({ fraction, tone, ticks = false }: { fraction: number; tone: Tone; ticks?: boolean }) {
  return (
    <span aria-hidden="true" className="relative block h-1.5 min-w-0 flex-1 rounded-full bg-foreground/[0.07]">
      <span className={cn("block h-full rounded-full", TONE_FILL[tone])} style={{ width: fraction > 0 ? `${Math.max(4, Math.min(1, fraction) * 100)}%` : 0 }} />
      {ticks &&
        [80, 90].map((t) => <span key={t} className="absolute -top-0.5 h-2.5 w-px bg-foreground/25" style={{ left: `${t}%` }} />)}
    </span>
  )
}

/** The ticket's clocks, each a bar and "52m / 1h", then a Budget row. Nothing at all when it has neither. */
export function TaskClocks({ task, className }: { task: Task; className?: string }) {
  const clocks = task.clocks ?? []
  const budget = task.agent
  if (clocks.length === 0 && !budget) return null
  const fraction = budget ? budget.spentUsd / budget.budgetUsd : 0
  const tone: Tone = fraction >= 1 ? "over" : fraction >= 0.8 ? "warn" : "plain"

  return (
    <section aria-labelledby="task-clocks-h" className={cn("flex flex-col gap-2", className)}>
      <h3 id="task-clocks-h" className="text-xs font-semibold">
        Clocks
      </h3>
      {clocks.map((c) => {
        const r = readClock(c.value, c.over)
        return (
          <div key={c.label} className="flex items-center gap-2.5 text-xs" role="group" aria-label={`${c.label}: ${r.text}`}>
            <span className="w-[110px] shrink-0 text-muted-foreground">{c.label}</span>
            <ClockBar fraction={r.fraction} tone={r.tone} />
            <span className={cn("w-24 shrink-0 text-end tabular-nums", TONE_INK[r.tone])}>{r.text}</span>
          </div>
        )
      })}
      {budget && (
        <div className="mt-1 flex flex-col gap-1.5 text-xs" role="group" aria-label={`Budget: ${usd(budget.spentUsd)} of ${usd(budget.budgetUsd)}`}>
          <div className="flex items-center gap-1.5">
            <span>Budget</span>
            <span className="flex-1" />
            <b className={cn("font-semibold tabular-nums", TONE_INK[tone])}>{usd(budget.spentUsd)}</b>
            <span className="text-muted-foreground">of {usd(budget.budgetUsd)}</span>
          </div>
          <div className="flex">
            <ClockBar fraction={fraction} tone={tone} ticks />
          </div>
        </div>
      )}
    </section>
  )
}

const clock = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`

/** The inspector's timer: focus on this task, or time it. UI only: nothing is counted to the task yet. */
export function TaskFocusRow({ task }: { task: Task }) {
  const [mode, setMode] = useState<null | "focus" | "timer">(null)
  const [running, setRunning] = useState(false)
  const [seconds, setSeconds] = useState(0)

  useEffect(() => {
    if (!running) return
    const t = setInterval(() => setSeconds((s) => (mode === "focus" ? Math.max(0, s - 1) : s + 1)), 1000)
    return () => clearInterval(t)
  }, [running, mode])

  const begin = (m: "focus" | "timer") => {
    setMode(m)
    setSeconds(m === "focus" ? 25 * 60 : 0)
    setRunning(true)
  }
  const stop = () => {
    setMode(null)
    setRunning(false)
  }

  return (
    <section aria-label="Focus" className="flex items-center gap-2.5">
      {mode ? (
        <>
          <div className="min-w-0 flex-1">
            <p className="font-mono text-lg tabular-nums">{clock(seconds)}</p>
            <p className="text-[10.5px] text-muted-foreground">{mode === "timer" ? "timing this task" : "focus on this task"}</p>
          </div>
          <Button size="xs" variant="secondary" type="button" onClick={() => setRunning((r) => !r)}>
            {running ? <Pause aria-hidden="true" /> : <Play aria-hidden="true" />}
            {running ? "Pause" : "Resume"}
          </Button>
          <Button size="xs" variant="secondary" type="button" onClick={stop}>
            <Square aria-hidden="true" /> Stop
          </Button>
        </>
      ) : (
        <>
          <div className="min-w-0 flex-1">
            <p className="text-xs font-medium tabular-nums">{task.spent ? `${task.spent} spent` : "No time yet"}</p>
            <p className="text-[10.5px] text-muted-foreground">Focus or time it: its minutes count here</p>
          </div>
          <Button size="xs" type="button" disabled={task.stage === "done"} title="A Pomodoro focus on this task" onClick={() => begin("focus")}>
            <Scan aria-hidden="true" /> Focus
          </Button>
          <Button size="xs" variant="secondary" type="button" disabled={task.stage === "done"} title="Count up while you work on it" onClick={() => begin("timer")}>
            <Timer aria-hidden="true" /> Timer
          </Button>
        </>
      )}
    </section>
  )
}
