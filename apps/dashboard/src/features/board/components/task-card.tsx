"use client"

import { BorderBeam } from "@hardness/ui/components/border-beam"
import { KanbanCard } from "@hardness/ui/components/kanban"
import { cn } from "@hardness/ui/lib/utils"
import { ArrowUpRight, MessageSquare, Play } from "lucide-react"
import type { MouseEvent, ReactNode } from "react"
import { useReducedMotion } from "@/shared/hooks/use-reduced-motion"
import type { DisplaySettings } from "../lib/display"
import { canApprove } from "../lib/stages"
import type { ChipTone, GitHubAttention, Project, StageId, Task } from "../types"
import { PriorityIcon } from "./priority-icon"
import { ProjectDot } from "./project-dot"

export type CardAnswer = "allow" | "deny"

/** What a card, its hover pill, its context menu and the board's keys can do. BoardColumns builds it once. */
export interface CardActions {
  start: (task: Task) => void
  approve: (task: Task) => void
  hold: (task: Task) => void
  looksRight: (task: Task) => void
  undoApprove: (task: Task) => void
  /** "Raise to $X and go on". */
  raise: (task: Task) => void
  answer: (task: Task, answer: CardAnswer) => void
  openSession: (task: Task) => void
  openPullRequest: (task: Task) => void
  /** Opens the inspector on the card (never closes it). */
  openCard: (task: Task) => void
  openFull: (task: Task) => void
  setDone: (task: Task, done: boolean) => void
  /** A move through the gate: refused ones say why and don't happen. */
  moveTo: (task: Task, stage: StageId) => void
  setProject: (task: Task, projectId: string | null) => void
  duplicate: (task: Task) => void
  /** Deletes the card, or the whole selection when the card is part of it. */
  remove: (task: Task) => void
  /** Optional: a card has no "Save as template" until the board can save one. */
  saveAsTemplate?: (task: Task) => void
}

interface TaskCardProps {
  task: Task
  project?: Project
  display: DisplaySettings
  actions: CardActions
  /** A click on the card itself; the board decides between open and multi-select. */
  onPress: (e: MouseEvent) => void
  selected?: boolean
  focused?: boolean
  /** The card's inspector is open. */
  open?: boolean
  /** Read-only grouping: the card cannot be dragged. */
  readOnly?: boolean
  /** Focus landed on the card. */
  onFocusCard?: () => void
}

const live = (task: Task) => task.state === "working" || task.state === "waiting"

/** Start shows in Approved, when the project has a folder to run in and no run is open (BoardLogic.canStart). */
export function canStart(task: Task, project: Project | undefined): boolean {
  return task.stage === "approved" && Boolean(project?.folder) && !live(task)
}

const hasSession = (task: Task) => task.runs.length > 0 || Boolean(task.agent)

/** Approve is offered from Triage (or Intake when the project skips it), while no agent works the card. */
export function showsApprove(task: Task, project: Project | undefined): boolean {
  return canApprove(task, project) && !live(task)
}

/** The card's one line about now: the run, else what it waits for (BoardCardView.nowLine). */
export function nowLine(task: Task, project: Project | undefined, showsPR: boolean): string | undefined {
  if (live(task)) {
    const run = task.line ?? (task.state === "waiting" ? task.ask : undefined) ?? (task.agent ? `${task.runs[0]?.harness ?? "Agent"} · ${task.agent.step}` : undefined)
    if (run) return run
  }
  if (task.approvesAt && task.stage === "triage") return `Approves itself at ${task.approvesAt}`
  if (task.approvedByLuna && task.stage === "approved") return `Approved by Luna · ${task.approvedByLuna}`
  if (showsApprove(task, project) && task.criteria.length > 0) return "Ready for your approval"
  if (showsPR && task.pr && task.stage !== "done") {
    return `PR #${task.pr.number}${task.pr.status === "running" && task.stage === "verify" ? " · CI running" : ""}`
  }
  return undefined
}

interface ChipSpec {
  text: string
  tone: ChipTone
  /** A label's hue, derived from its name. */
  hue?: number
}

const GITHUB_CHIP: Record<GitHubAttention, { text: string; tone: ChipTone }> = {
  "checks-failing": { text: "Checks failing", tone: "bad" },
  "changes-asked": { text: "Changes asked", tone: "warn" },
  conflicts: { text: "Conflicts", tone: "bad" },
  "ready-to-merge": { text: "Ready to merge", tone: "good" },
  "review-asked": { text: "Review asked", tone: "plain" },
}

const hueOf = (name: string) => [...name].reduce((h, c) => (h * 31 + c.charCodeAt(0)) % 360, 7)

function dueChip(task: Task): ChipSpec | null {
  if (!task.due || task.stage === "done") return null
  const due = task.due
  if (/overdue/i.test(due)) return { text: "Overdue", tone: "bad" }
  if (/^today/i.test(due)) return { text: "Due today", tone: task.dueSoon ? "bad" : "plain" }
  if (/^tomorrow/i.test(due)) return { text: "Due tomorrow", tone: "plain" }
  return { text: `Due ${due.split(",")[0]}`, tone: task.dueSoon ? "bad" : "plain" }
}

function timeChip(task: Task): string | null {
  if (!task.estimate) return null
  const start = task.planned?.match(/\d{1,2}:\d{2}/)?.[0]
  return start ? `${start} · ${task.estimate}` : task.estimate
}

function costOf(task: Task): number {
  return task.agent?.spentUsd ?? task.runs.reduce((sum, r) => sum + r.costUsd, 0)
}

/** The chips in the notch's order (BoardCardView.tagChips). Plain unless they warn. */
export function chipsOf(task: Task, display: DisplaySettings): ChipSpec[] {
  const on = (p: DisplaySettings["onCards"][number]) => display.onCards.includes(p)
  const out: ChipSpec[] = []
  if (task.engine) out.push({ text: task.engine, tone: "plain" })
  if (task.budgetPaused) out.push({ text: task.budgetPaused.text, tone: "bad" })
  if (task.clock) out.push({ text: task.clock.text, tone: task.clock.tone })
  if (task.criteria.length > 0) {
    const met = task.criteria.filter((c) => c.done).length
    out.push({ text: task.stage === "evidence" ? `${met}/${task.criteria.length} criteria` : `${task.criteria.length} criteria`, tone: "plain" })
  }
  const time = on("estimate") ? timeChip(task) : null
  if (time) out.push({ text: time, tone: "plain" })
  const due = dueChip(task)
  if (due) out.push(due)
  if (on("type") && task.type === "bug") out.push({ text: "bug", tone: "bad" })
  if (task.github && task.stage !== "done") out.push(GITHUB_CHIP[task.github])
  if (on("labels")) for (const l of task.labels.slice(0, 3)) out.push({ text: l, tone: "plain", hue: hueOf(l) })
  if (task.subtasks.length > 0) out.push({ text: `${task.subtasks.filter((s) => s.done).length}/${task.subtasks.length}`, tone: "plain" })
  if (task.rolledOver && task.stage !== "done") out.push({ text: task.rolledOver === 1 ? "Rolled over" : `Rolled ${task.rolledOver}×`, tone: "warn" })
  if (on("branch") && task.branch) out.push({ text: task.branch, tone: "plain" })
  const effort = task.runs[0]?.model.split("·")[1]?.trim()
  if (on("effort") && effort) out.push({ text: effort, tone: "plain" })
  if (on("updated")) out.push({ text: task.updatedAt, tone: "plain" })
  if (on("agent") && task.runs.length > 0 && !live(task)) out.push({ text: task.runs[0].harness, tone: "plain" })
  if (display.cost && costOf(task) > 0) out.push({ text: `$${costOf(task).toFixed(2)}`, tone: "plain" })
  return out
}

const TONE: Record<ChipTone, string> = {
  plain: "bg-foreground/5 text-muted-foreground",
  good: "bg-state-finished/15 text-state-finished-text",
  warn: "bg-state-approval/15 text-state-approval-text",
  bad: "bg-state-error/15 text-state-error-text",
}

function Chip({ chip }: { chip: ChipSpec }) {
  return (
    <span data-chip="" className={cn("inline-flex items-center gap-[3px] rounded-full px-1.5 py-px text-[10px] leading-[14px] tabular-nums whitespace-nowrap", TONE[chip.tone])}>
      {chip.hue !== undefined && <span aria-hidden="true" className="size-[5px] rounded-full" style={{ backgroundColor: `hsl(${chip.hue} 55% 55%)` }} />}
      {chip.text}
    </span>
  )
}

const BUTTON = "rounded-[5px] px-[7px] py-px text-[10px] leading-4 outline-none focus-visible:ring-2 focus-visible:ring-ring"
const ACCENT = cn(BUTTON, "bg-primary font-semibold text-primary-foreground hover:bg-primary/85")
const QUIET = cn(BUTTON, "bg-foreground/6 text-foreground hover:bg-foreground/10")
const LINK = "rounded-xs text-[10.5px] outline-none hover:underline focus-visible:ring-2 focus-visible:ring-ring"
const PILL_BUTTON = "inline-flex size-5 items-center justify-center rounded-xs text-muted-foreground outline-none hover:bg-foreground/10 hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring"

/** A button on a card acts alone: it neither starts a drag nor opens the inspector. */
const alone = (fn: () => void) => (e: MouseEvent) => {
  e.stopPropagation()
  fn()
}

function Actions({ children }: { children: ReactNode }) {
  return (
    <div data-slot="card-actions" className="flex flex-wrap items-center gap-1.5">
      {children}
    </div>
  )
}

/** One card (BoardCardView): top row, title, start or now line, phase bar, chips, then the one action row that applies. */
export function TaskCard({ task, project, display, actions, onPress, selected, focused, open, readOnly, onFocusCard }: TaskCardProps) {
  const reducedMotion = useReducedMotion()
  const { state } = task
  const done = task.stage === "done"
  const working = state === "working"
  const waiting = state === "waiting"
  const over = waiting && Boolean(task.waitingOver)
  const showsStart = canStart(task, project)
  const now = display.runsOnCards ? nowLine(task, project, display.onCards.includes("pr")) : undefined
  const chips = chipsOf(task, display)
  const showId = display.onCards.includes("id")
  const showProject = display.onCards.includes("project") && Boolean(project)
  const showsTopRow = showId || showProject || task.priority !== "none" || showsStart
  const startLine = showsStart && !now ? task.startLine : undefined
  const progress = Math.round((task.agent?.progress ?? 0) * 100)
  const approve = showsApprove(task, project)
  const pill = {
    start: showsStart,
    session: hasSession(task),
    pr: Boolean(task.pr),
  }

  const actionRow = (() => {
    if (waiting) {
      return (
        <Actions>
          <button type="button" className={ACCENT} onClick={alone(() => actions.answer(task, "allow"))}>
            Allow
          </button>
          <button type="button" className={QUIET} onClick={alone(() => actions.answer(task, "deny"))}>
            Deny
          </button>
        </Actions>
      )
    }
    if (approve && !working) {
      return (
        <Actions>
          <button type="button" className={ACCENT} onClick={alone(() => actions.approve(task))}>
            Approve
          </button>
          {task.approvesAt && (
            <button type="button" className={QUIET} onClick={alone(() => actions.hold(task))}>
              Hold
            </button>
          )}
          {task.criteria.length > 0 && (
            <button type="button" className={cn(LINK, "text-muted-foreground")} onClick={alone(() => actions.openCard(task))}>
              Edit criteria
            </button>
          )}
        </Actions>
      )
    }
    if (task.stage === "evidence" && !working) {
      return (
        <Actions>
          <button type="button" className={ACCENT} onClick={alone(() => actions.looksRight(task))}>
            Looks right
          </button>
        </Actions>
      )
    }
    if (task.approvedByLuna && task.stage === "approved") {
      return (
        <Actions>
          <button type="button" className={cn(LINK, "text-primary")} onClick={alone(() => actions.undoApprove(task))}>
            Undo
          </button>
        </Actions>
      )
    }
    if (task.budgetPaused) {
      return (
        <Actions>
          <button type="button" className={cn(LINK, "text-primary")} onClick={alone(() => actions.raise(task))}>
            Raise to {task.budgetPaused.raiseTo} and go on
          </button>
        </Actions>
      )
    }
    return null
  })()

  return (
    <KanbanCard
      id={task.id}
      name={task.title}
      onClick={onPress}
      onFocus={onFocusCard}
      data-selected={selected ? "" : undefined}
      data-open={open ? "" : undefined}
      data-kanban-no-drag={readOnly ? "" : undefined}
      className={cn(
        "group/card relative flex flex-col gap-[5px] rounded-md border-foreground/8 px-[9px] py-2 text-left shadow-none",
        working && reducedMotion && "inset-ring-[1.5px] inset-ring-state-working",
        // strokeBorder: the 2px frame sits inside the card, replacing its 8% stroke.
        waiting && cn("border-transparent inset-ring-2", over ? "inset-ring-state-error" : "inset-ring-state-approval"),
        waiting && "mt-2",
        (selected || focused) && "outline-2 outline-primary outline-solid",
        open && !selected && !focused && "bg-accent/40",
        readOnly && "cursor-pointer active:cursor-pointer",
      )}
    >
      {waiting && (
        <span
          data-slot="waiting-tab"
          className={cn(
            "absolute -top-2 left-2.5 rounded-xs px-1.5 py-px text-[9.5px] leading-[14px] font-bold text-black/85",
            over ? "bg-state-error" : "bg-state-approval",
          )}
        >
          {over ? "Over · waiting on you" : "Waiting on you"}
        </span>
      )}

      {showsTopRow && (
        <div data-slot="card-top" className="flex min-h-3.5 items-center gap-[5px]">
          <PriorityIcon priority={task.priority} className="size-3" />
          {showId && <span className="font-mono text-[10px] text-muted-foreground">{task.id}</span>}
          {showProject && project && <ProjectDot color={project.color} />}
          {showsStart && (
            <button type="button" title="Start the project's harness on this ticket (S)" className={cn(ACCENT, "ml-auto group-hover/card:invisible")} onClick={alone(() => actions.start(task))}>
              Start
            </button>
          )}
        </div>
      )}

      <p className={cn("line-clamp-3 text-xs leading-snug font-medium", done && "text-muted-foreground line-through")}>{task.title}</p>

      {startLine && <p className="truncate text-[10.5px] text-muted-foreground">{startLine}</p>}

      {now && (
        <div className="flex items-center gap-1">
          <button
            type="button"
            title="Open the session"
            className={cn("min-w-0 truncate rounded-xs text-left text-[10.5px] outline-none hover:underline focus-visible:ring-2 focus-visible:ring-ring", waiting ? "text-state-approval-text" : "text-muted-foreground")}
            onClick={alone(() => actions.openSession(task))}
          >
            {now}
          </button>
          {task.unread && <span role="img" aria-label="New in the session" className="size-[5px] shrink-0 rounded-full bg-primary" />}
        </div>
      )}

      {working && task.agent && (
        <div role="progressbar" aria-label="Phase" aria-valuemin={0} aria-valuemax={100} aria-valuenow={progress} className="h-[3px] overflow-hidden rounded-full bg-foreground/7">
          <span className="block h-full rounded-full bg-state-working" style={{ width: `${progress}%` }} />
        </div>
      )}

      {chips.length > 0 && (
        <div className="flex flex-wrap gap-1">
          {chips.map((c, i) => (
            <Chip key={`${i}-${c.text}`} chip={c} />
          ))}
        </div>
      )}

      {actionRow}

      {(pill.start || pill.session || pill.pr) && (
        <div
          data-slot="card-pill"
          className="absolute top-1 right-1 flex items-center gap-0.5 rounded-md border bg-popover/95 p-0.5 opacity-0 shadow-xs backdrop-blur-sm group-focus-within/card:opacity-100 group-hover/card:opacity-100"
        >
          {pill.start && (
            <button type="button" aria-label="Start this task" title="Start the project's harness on this ticket (S)" className={PILL_BUTTON} onClick={alone(() => actions.start(task))}>
              <Play aria-hidden="true" className="size-3 fill-current" />
            </button>
          )}
          {pill.session && (
            <button type="button" aria-label="Open session" title="Open the session (O)" className={PILL_BUTTON} onClick={alone(() => actions.openSession(task))}>
              <MessageSquare aria-hidden="true" className="size-3" />
            </button>
          )}
          {pill.pr && (
            <button type="button" aria-label="Open pull request" title="Open the pull request (P)" className={PILL_BUTTON} onClick={alone(() => actions.openPullRequest(task))}>
              <ArrowUpRight aria-hidden="true" className="size-3" />
            </button>
          )}
        </div>
      )}

      {working && !reducedMotion && (
        // Magic UI Border Beam: working blue into thinking lavender orbits the border. Reduce Motion gets a still ring.
        <span data-slot="working-beam" aria-hidden="true" className="pointer-events-none absolute inset-0 rounded-[inherit]">
          <BorderBeam size={60} duration={5} borderWidth={1.5} colorFrom="var(--state-working)" colorTo="var(--state-thinking)" />
        </span>
      )}
    </KanbanCard>
  )
}
