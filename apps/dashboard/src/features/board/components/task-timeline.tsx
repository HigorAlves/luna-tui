"use client"

import { SegmentGroup, SegmentGroupItem, SegmentGroupItemText } from "@hardness/ui/components/segment-group"
import { cn } from "@hardness/ui/lib/utils"
import { Check } from "lucide-react"
import { useState } from "react"
import { STAGE_BY_ID } from "../lib/stages"
import type { Task, TimelineStage } from "../types"
import { ActorAvatar } from "./actor-avatar"
import { TaskTimeSplit } from "./task-time-split"

export type TimelineMode = "stages" | "everything"

function Marker({ status }: { status: TimelineStage["status"] }) {
  return (
    <span
      aria-hidden="true"
      className={cn(
        "absolute -left-[7px] top-1 flex size-3.5 items-center justify-center rounded-full bg-background ring-2",
        status === "past" && "bg-state-finished text-white ring-state-finished",
        status === "now" && "ring-state-working",
        status === "next" && "ring-border",
      )}
    >
      {status === "past" && <Check className="size-2.5" strokeWidth={3} />}
      {status === "now" && <span className="size-1.5 rounded-full bg-state-working" />}
    </span>
  )
}

function Events({ stage }: { stage: TimelineStage }) {
  if (!stage.events?.length) return null
  return (
    <ul className="mt-1.5 flex flex-col gap-1">
      {stage.events.map((e) => (
        <li key={`${e.at}-${e.text}`} className="flex items-center gap-2 text-xs">
          <span className="w-9 shrink-0 font-mono text-muted-foreground">{e.at}</span>
          <ActorAvatar actor={e.actor} />
          <span className={cn("min-w-0", e.now && "font-semibold text-state-working-text")}>{e.text}</span>
        </li>
      ))}
    </ul>
  )
}

/** The task's history, stage by stage. Past stages keep a line, the current one is open, the rest are named ahead. */
export function TaskTimeline({ stages, mode }: { stages: TimelineStage[]; mode: TimelineMode }) {
  if (stages.length === 0) return <p className="text-xs text-muted-foreground">No history yet</p>
  const shown = stages.filter((s) => s.status !== "next")
  const next = stages.filter((s) => s.status === "next")

  return (
    <ol className="relative ml-1.5 flex flex-col gap-3 border-l border-border pl-4">
      {shown.map((s) => (
        <li key={s.stage} data-status={s.status} aria-current={s.status === "now" ? "step" : undefined} className="relative">
          <Marker status={s.status} />
          <div className="flex items-baseline gap-2 text-sm">
            <b>{STAGE_BY_ID[s.stage].name}</b>
            {s.duration && <span className={cn("text-xs", s.status === "now" ? "font-semibold text-state-working-text" : "text-muted-foreground")}>{s.duration}</span>}
            <span className="ml-auto text-xs text-muted-foreground">{s.when}</span>
          </div>
          {s.summary && (
            <p className="mt-1 flex items-center gap-2 text-xs">
              <ActorAvatar actor={s.summary.actor} />
              {s.summary.text}
            </p>
          )}
          {s.waitedOnYou && (
            <p className="mt-1">
              <span className="rounded-xs bg-state-approval/15 px-1.5 py-0.5 text-xs font-semibold text-state-approval-text">{s.waitedOnYou}</span>
            </p>
          )}
          {(s.status === "now" || mode === "everything") && <Events stage={s} />}
        </li>
      ))}
      {next[0] && (
        <li data-status="next" className="relative text-muted-foreground">
          <Marker status="next" />
          <div className="flex items-baseline gap-2 text-sm">
            <b className="font-semibold">{STAGE_BY_ID[next[0].stage].name}</b>
            <span className="ml-auto text-xs">{next[0].when}</span>
          </div>
        </li>
      )}
      {next.length > 1 && (
        <li data-status="next" className="relative text-muted-foreground">
          <Marker status="next" />
          <b className="text-sm font-semibold">{next.slice(1).map((s) => STAGE_BY_ID[s.stage].name).join(" · ")}</b>
        </li>
      )}
    </ol>
  )
}

/** The time split, the Stages | Everything switch and the timeline: the Timeline tab on both surfaces. */
export function TaskTimelinePanel({ task, defaultMode = "stages" }: { task: Task; defaultMode?: TimelineMode }) {
  const [mode, setMode] = useState<TimelineMode>(defaultMode)
  return (
    <div className="flex flex-col gap-4">
      <div className="flex flex-wrap items-start gap-3">
        {task.timeSplit ? <TaskTimeSplit split={task.timeSplit} className="min-w-0 flex-1" /> : <span className="flex-1" />}
        <SegmentGroup
          aria-label="Timeline detail"
          value={mode}
          onValueChange={({ value }) => value && setMode(value as TimelineMode)}
          className="shrink-0 gap-0 rounded-sm bg-muted p-0.5 text-xs"
        >
          <SegmentGroupItem value="stages" className="px-2 py-0.5">
            <SegmentGroupItemText>Stages</SegmentGroupItemText>
          </SegmentGroupItem>
          <SegmentGroupItem value="everything" className="px-2 py-0.5">
            <SegmentGroupItemText>Everything</SegmentGroupItemText>
          </SegmentGroupItem>
        </SegmentGroup>
      </div>
      <TaskTimeline stages={task.timeline} mode={mode} />
    </div>
  )
}
