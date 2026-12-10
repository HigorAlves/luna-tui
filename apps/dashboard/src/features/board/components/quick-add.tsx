"use client"

import { toast } from "@hardness/ui/components/sonner"
import { Plus } from "lucide-react"
import { type KeyboardEvent, useEffect, useRef, useState } from "react"
import { useCreateTask } from "../hooks/use-board"
import { parseQuickCapture } from "../lib/quick-capture"
import type { Project } from "../types"

interface QuickAddProps {
  projects: Project[]
  /** The project a task lands in when no `@project` token names one. */
  defaultProjectId: string | null
  open: boolean
  onOpenChange: (open: boolean) => void
  /** ⇧↩: the New task sheet. */
  onOpenSheet: () => void
}

/** 90 → "1h 30m", 45 → "45m", 180 → "3h". */
export function formatEstimate(minutes: number): string {
  const h = Math.floor(minutes / 60)
  const m = minutes % 60
  return [h ? `${h}h` : "", m ? `${m}m` : ""].filter(Boolean).join(" ")
}

/** Intake's quick add: a button that turns into one field, reading `#label @project =45m !1 tomorrow`. */
export function QuickAdd({ projects, defaultProjectId, open, onOpenChange, onOpenSheet }: QuickAddProps) {
  const create = useCreateTask()
  const [text, setText] = useState("")
  const input = useRef<HTMLInputElement>(null)

  useEffect(() => {
    if (open) input.current?.focus()
  }, [open])

  const close = () => {
    setText("")
    onOpenChange(false)
  }

  const submit = () => {
    const capture = parseQuickCapture(text)
    if (!capture.title) return
    const named = capture.project?.toLowerCase()
    const project = named ? projects.find((p) => p.id.toLowerCase() === named || p.name.toLowerCase() === named) : undefined
    create.mutate(
      {
        title: capture.title,
        projectId: project?.id ?? defaultProjectId,
        labels: capture.labels.length ? capture.labels : undefined,
        priority: capture.priority,
        estimate: capture.estimateMinutes ? formatEstimate(capture.estimateMinutes) : undefined,
        planned: capture.planned,
      },
      { onError: (e) => toast.error(e instanceof Error ? e.message : "Couldn't add the task") },
    )
    setText("")
  }

  const onKeyDown = (e: KeyboardEvent<HTMLInputElement>) => {
    if (e.key === "Escape") {
      e.preventDefault()
      e.stopPropagation()
      close()
    } else if (e.key === "Enter" && !e.nativeEvent.isComposing) {
      e.preventDefault()
      if (e.shiftKey) {
        close()
        onOpenSheet()
      } else submit()
    }
  }

  if (!open) {
    return (
      <button
        type="button"
        onClick={() => onOpenChange(true)}
        className="flex items-center gap-1.5 rounded-xs p-1 text-xs text-muted-foreground outline-none hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring"
      >
        <Plus aria-hidden="true" className="size-3" />
        Add to Intake
      </button>
    )
  }

  return (
    <div className="flex flex-col gap-1 rounded-lg border border-foreground/8 bg-card p-2">
      <input
        ref={input}
        value={text}
        onChange={(e) => setText(e.target.value)}
        onKeyDown={onKeyDown}
        placeholder="Task title"
        aria-label="Task title"
        autoComplete="off"
        className="w-full bg-transparent text-xs font-medium outline-none placeholder:text-muted-foreground"
      />
      <p className="text-[10px] text-muted-foreground">↩ create · ⇧↩ open the sheet · esc</p>
    </div>
  )
}
