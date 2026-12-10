"use client"

import { Button } from "@hardness/ui/components/button"
import { CircularProgress } from "@hardness/ui/components/circular-progress"
import { toast } from "@hardness/ui/components/sonner"
import { cn } from "@hardness/ui/lib/utils"
import { Play } from "lucide-react"
import { useBoard, useApprove, useHold, useLooksRight, useUndoApprove } from "../hooks/use-board"
import { canApprove } from "../lib/stages"
import type { Project, Task } from "../types"

/** "$1.42" or "$5". */
export const usd = (n: number) => (Number.isInteger(n) ? `$${n}` : `$${n.toFixed(2)}`)

/** What the dashboard can't do yet (it has no machine behind it): a toast says so. */
export const comesLater = (what: string) => () => toast(`${what} comes later.`)

const reason = (e: unknown) => (e instanceof Error ? e.message : "That didn't work")

/** A run is live while an agent works or waits on you. */
export const isLive = (task: Task) => task.state === "working" || task.state === "waiting"

/** Start needs a project with a folder, and a stage that is started from (not Intake, not Done). */
export function canStart(task: Task, project: Project | undefined): boolean {
  return Boolean(project?.folder) && task.stage !== "intake" && task.stage !== "done" && !isLive(task)
}

/** "Start the job" in Verify when GitHub wants something; "Start again" after a run; else "Start". */
export function startTitle(task: Task): string {
  if (task.stage === "verify" && task.github) return "Start the job"
  return task.runs.length > 0 ? "Start again" : "Start"
}

/** The words on the strip: a bold lead and the rest. */
export function runWords(task: Task): { lead: string; rest: string } {
  const a = task.agent
  if (a && isLive(task)) return { lead: a.label, rest: `${a.phase} · ${usd(a.spentUsd)} of ${usd(a.budgetUsd)}` }
  if (task.approvesAt) return { lead: "Not started", rest: `Approves itself at ${task.approvesAt}` }
  if (task.approvedByLuna) return { lead: "Not started", rest: `Approved by Luna · ${task.approvedByLuna}` }
  const last = task.runs[0]
  if (last) return { lead: last.label, rest: `${last.status} · ${last.duration} · ${usd(last.costUsd)}` }
  return { lead: "Not started", rest: "" }
}

/** What you can do from the run's card, by state: Stop and Open session; Hold and Approve; Undo and Start; Start and Looks right; Start; Pick its folder. */
export function RunActions({ task, project, variant = "inspector" }: { task: Task; project?: Project; variant?: "inspector" | "full" }) {
  const approve = useApprove()
  const looksRight = useLooksRight()
  const hold = useHold()
  const undo = useUndoApprove()
  const full = variant === "full"
  const size = full ? "sm" : "xs"
  const fail = { onError: (e: unknown) => toast.error(reason(e)) }
  const id = task.id

  const open = (
    <Button key="open" size={size} variant="secondary" type="button" onClick={comesLater("Opening a session")}>
      Open session
    </Button>
  )
  const stop = (
    <Button key="stop" size={size} variant="ghost" type="button" onClick={comesLater("Stopping a run")}>
      Stop
    </Button>
  )
  const start = (title: string, variant: "default" | "secondary") => (
    <Button key="start" size={size} variant={variant} type="button" onClick={comesLater("Starting a run")}>
      <Play aria-hidden="true" className="size-2.5 fill-current" />
      {title}
    </Button>
  )

  if (isLive(task)) return <>{full ? [open, task.state === "working" && stop] : [task.state === "working" && stop, open]}</>
  if (canApprove(task, project)) {
    return (
      <>
        {!full && task.approvesAt && (
          <Button size={size} variant="ghost" type="button" title="Don't approve it by itself: it waits for your Approve" onClick={() => hold.mutate({ id }, fail)}>
            Hold
          </Button>
        )}
        <Button size={size} type="button" title="The plan is agreed: it goes to Approved, to wait for Start" onClick={() => approve.mutate({ id }, fail)}>
          Approve
        </Button>
      </>
    )
  }
  if (task.stage === "approved" && task.approvedByLuna) {
    return (
      <>
        {!full && (
          <Button size={size} variant="secondary" type="button" title="Back to Triage: it waits for your Approve" onClick={() => undo.mutate({ id }, fail)}>
            Undo
          </Button>
        )}
        {canStart(task, project) && start("Start", "default")}
      </>
    )
  }
  if (task.stage === "evidence") {
    return (
      <>
        {canStart(task, project) && start("Start", "secondary")}
        <Button size={size} type="button" title="You've seen the evidence: it goes to Ship" onClick={() => looksRight.mutate({ id }, fail)}>
          Looks right
        </Button>
      </>
    )
  }
  if (canStart(task, project)) return start(startTitle(task), "default")
  if (task.projectId && !project?.folder) {
    return (
      <Button size={size} variant="secondary" type="button" onClick={comesLater("Picking a folder")}>
        Pick its folder…
      </Button>
    )
  }
  return null
}

/** The run's card: a ring and what it says, the engine, and the actions for the card's state. */
export function TaskRunStrip({ task, variant = "inspector" }: { task: Task; variant?: "inspector" | "full" }) {
  const { data: board } = useBoard()
  const project = board?.projects.find((p) => p.id === task.projectId)
  const live = isLive(task)
  const waiting = task.state === "waiting"
  const words = runWords(task)
  const full = variant === "full"
  const agent = task.agent
  const harness = task.runs[0]?.harness ?? "The agent"
  const engine = task.engine ?? task.runs[0]?.model

  return (
    <section
      aria-label="Run"
      className={cn(
        "flex flex-wrap items-center gap-x-3 gap-y-2 rounded-[10px] bg-card px-3 ring-[1.5px]",
        full ? "py-3" : "py-2",
        live ? (waiting ? "ring-state-approval" : "ring-state-working") : "ring-border",
      )}
    >
      {live && agent ? (
        <CircularProgress
          aria-label="Agent progress"
          value={Math.round(agent.progress * 100)}
          size={full ? 24 : 18}
          thickness={3}
          className={waiting ? "text-state-approval" : "text-state-working"}
        />
      ) : (
        <span aria-hidden="true" className={cn("shrink-0 rounded-full border-2 border-muted-foreground/30", full ? "size-6" : "size-[18px]")} />
      )}
      <div className="min-w-0 flex-1 basis-40">
        {full && live && agent ? (
          <>
            <p className="text-sm font-semibold">
              {harness} is {words.lead.toLowerCase()} · {agent.phase}
            </p>
            <p className="text-xs text-muted-foreground">
              {agent.step} · {agent.elapsed} · {usd(agent.spentUsd)} of {usd(agent.budgetUsd)}
            </p>
          </>
        ) : (
          <p className="text-xs">
            <b className="font-semibold">{words.lead}</b>
            {words.rest && <span className="text-muted-foreground">{` · ${words.rest}`}</span>}
          </p>
        )}
        {!full && task.startLine && !live && <p className="text-[11px] text-muted-foreground">{task.startLine}</p>}
      </div>
      {engine && <span className="shrink-0 text-[11px] text-muted-foreground">{engine}</span>}
      <div className="flex shrink-0 items-center gap-1.5">
        <RunActions task={task} project={project} variant={variant} />
      </div>
    </section>
  )
}
