"use client"

import {
  ContextMenu,
  ContextMenuContent,
  ContextMenuItem,
  ContextMenuSeparator,
  ContextMenuSub,
  ContextMenuSubContent,
  ContextMenuSubTrigger,
  ContextMenuTrigger,
} from "@hardness/ui/components/context-menu"
import type { KeyboardEvent, ReactNode } from "react"
import { STAGES, canApprove, placement } from "../lib/stages"
import type { Project, StageId, Task } from "../types"
import { type CardActions, canStart } from "./task-card"

interface CardContextMenuProps {
  task: Task
  project?: Project
  projects: Project[]
  actions: CardActions
  /** The card. */
  children: ReactNode
}

/** The stages a "Move to" can reach: through the gate, and out of Done only back to Intake. */
export function reachableStages(task: Task, project: Project | undefined): StageId[] {
  return STAGES.filter((s) => {
    if (s.id === task.stage) return false
    if (task.stage === "done") return s.id === "intake"
    return placement(task, s.id, project).ok
  }).map((s) => s.id)
}

/** The right-click menu (BoardView.cardMenu): only the items that are valid for this card. */
export function CardContextMenu({ task, project, projects, actions, children }: CardContextMenuProps) {
  const reachable = reachableStages(task, project)
  const hasRun = task.runs.length > 0 || Boolean(task.agent)
  const done = task.stage === "done"

  // The menu key, or Shift+F10, asks for the menu at the focused card: send it the contextmenu event a right-click would.
  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.key !== "ContextMenu" && !(e.key === "F10" && e.shiftKey)) return
    const card = (e.target as HTMLElement).closest("[data-kanban-card]")
    if (!card) return
    e.preventDefault()
    const box = card.getBoundingClientRect()
    card.dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true, clientX: box.left + 24, clientY: box.top + 16 }))
  }

  return (
    <ContextMenu>
      <ContextMenuTrigger onKeyDown={onKeyDown}>{children}</ContextMenuTrigger>
      <ContextMenuContent className="min-w-44">
        <ContextMenuItem onSelect={() => actions.setDone(task, !done)}>{done ? "Mark as not done" : "Mark as done"}</ContextMenuItem>
        {canApprove(task, project) && <ContextMenuItem onSelect={() => actions.approve(task)}>Approve</ContextMenuItem>}
        {task.stage === "evidence" && <ContextMenuItem onSelect={() => actions.looksRight(task)}>Looks right</ContextMenuItem>}
        {hasRun ? (
          <ContextMenuItem onSelect={() => actions.openSession(task)}>Open session</ContextMenuItem>
        ) : (
          canStart(task, project) && <ContextMenuItem onSelect={() => actions.start(task)}>Start</ContextMenuItem>
        )}
        {task.pr && <ContextMenuItem onSelect={() => actions.openPullRequest(task)}>Open pull request</ContextMenuItem>}
        <ContextMenuSeparator />
        <ContextMenuItem onSelect={() => actions.openCard(task)}>Open card</ContextMenuItem>
        <ContextMenuItem onSelect={() => actions.openFull(task)}>Open full page</ContextMenuItem>
        {reachable.length > 0 && (
          <ContextMenuSub>
            <ContextMenuSubTrigger>Move to</ContextMenuSubTrigger>
            <ContextMenuSubContent>
              {reachable.map((id) => (
                <ContextMenuItem key={id} onSelect={() => actions.moveTo(task, id)}>
                  {STAGES.find((s) => s.id === id)?.name}
                </ContextMenuItem>
              ))}
            </ContextMenuSubContent>
          </ContextMenuSub>
        )}
        <ContextMenuSub>
          <ContextMenuSubTrigger>Project</ContextMenuSubTrigger>
          <ContextMenuSubContent>
            <ContextMenuItem onSelect={() => actions.setProject(task, null)}>No project</ContextMenuItem>
            {projects.map((p) => (
              <ContextMenuItem key={p.id} onSelect={() => actions.setProject(task, p.id)}>
                {p.name}
              </ContextMenuItem>
            ))}
          </ContextMenuSubContent>
        </ContextMenuSub>
        {actions.saveAsTemplate && <ContextMenuItem onSelect={() => actions.saveAsTemplate?.(task)}>Save as template</ContextMenuItem>}
        <ContextMenuItem onSelect={() => actions.duplicate(task)}>Duplicate</ContextMenuItem>
        <ContextMenuSeparator />
        <ContextMenuItem variant="destructive" onSelect={() => actions.remove(task)}>
          Delete
        </ContextMenuItem>
      </ContextMenuContent>
    </ContextMenu>
  )
}
