"use client"

import { ContextMenu, ContextMenuContent, ContextMenuItem, ContextMenuSeparator, ContextMenuTrigger } from "@hardness/ui/components/context-menu"
import { Kbd } from "@hardness/ui/components/kbd"
import {
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarInput,
  SidebarMenu,
  SidebarMenuBadge,
  SidebarMenuButton,
  SidebarMenuItem,
} from "@hardness/ui/components/sidebar"
import { toast } from "@hardness/ui/components/sonner"
import { Bookmark, Copy, Flag, FolderPlus, LayoutDashboard, type LucideIcon, PlayCircle, Search } from "lucide-react"
import Link from "next/link"
import { useRouter, useSearchParams } from "next/navigation"
import { useEffect, useRef, useState } from "react"
import { useBoard, useCreateTask, useDeleteView } from "../hooks/use-board"
import type { Board, BoardView, Task } from "../types"
import { ProjectDot } from "./project-dot"

const BOARD = "/dashboard/board"

const VIEW_ICON: Record<BoardView["icon"], LucideIcon> = {
  everything: LayoutDashboard,
  agents: PlayCircle,
  due: Flag,
  saved: Bookmark,
}

const open = (tasks: Task[]) => tasks.filter((t) => t.stage !== "done")

/** What each built-in view lists; a saved view shows no count. */
export function viewCount(board: Board, view: BoardView): number | undefined {
  const tasks = open(board.tasks)
  if (view.id === "everything") return tasks.length
  if (view.id === "agents") return tasks.filter((t) => t.state === "working").length
  if (view.id === "due") return tasks.filter((t) => t.dueSoon).length
  return undefined
}

const isEditable = (el: EventTarget | null) => {
  if (!(el instanceof HTMLElement)) return false
  return el.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(el.tagName)
}

/** "Find a task": writes `?q`, and "/" jumps here when focus isn't in a field. */
function FindATask({ value, onChange }: { value: string; onChange: (value: string) => void }) {
  const ref = useRef<HTMLInputElement>(null)
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "/" || e.metaKey || e.ctrlKey || e.altKey || e.defaultPrevented || isEditable(e.target)) return
      e.preventDefault()
      ref.current?.focus()
    }
    document.addEventListener("keydown", onKey)
    return () => document.removeEventListener("keydown", onKey)
  }, [])

  return (
    <SidebarGroup className="group-data-[collapsible=icon]:hidden">
      <div className="relative">
        <Search aria-hidden="true" className="pointer-events-none absolute start-2.5 top-2.5 size-3.5 text-muted-foreground" />
        <SidebarInput
          ref={ref}
          type="search"
          aria-label="Find a task"
          placeholder="Find a task"
          value={value}
          onChange={(e) => onChange(e.target.value)}
          onKeyDown={(e) => e.key === "Escape" && e.currentTarget.blur()}
          className="ps-8 pe-8 [&::-webkit-search-cancel-button]:hidden"
        />
        <Kbd aria-hidden="true" className="pointer-events-none absolute end-2 top-1.5">
          /
        </Kbd>
      </div>
    </SidebarGroup>
  )
}

const later = (what: string) => () => toast(`${what} comes later.`)

/** The board's own sidebar sections, under the main nav: Find a task, Views, Projects, Templates and New project. Selections live in the URL. */
export function BoardSidebarSections() {
  const { data: board } = useBoard()
  const params = useSearchParams()
  const router = useRouter()
  const deleteView = useDeleteView()
  const createTask = useCreateTask()
  const urlQuery = params.get("q") ?? ""
  const [q, setQ] = useState(urlQuery)
  useEffect(() => setQ(urlQuery), [urlQuery])
  if (!board) return null

  const view = params.get("view") ?? "everything"
  const project = params.get("project")
  const href = (key: string, value: string | null) => {
    const next = new URLSearchParams(params.toString())
    if (value === null || value === "" || (key === "view" && value === "everything")) next.delete(key)
    else next.set(key, value)
    const qs = next.toString()
    return qs ? `${BOARD}?${qs}` : BOARD
  }
  const go = (key: string, value: string | null) => router.replace(href(key, value), { scroll: false })

  const fromTemplate = (t: Board["templates"][number]) =>
    createTask.mutate({ title: t.name, projectId: null, estimate: t.estimate }, { onSuccess: (task) => go("task", task.id) })

  return (
    <>
      <FindATask
        value={q}
        onChange={(value) => {
          setQ(value)
          go("q", value)
        }}
      />

      <SidebarGroup>
        <SidebarGroupLabel>Views</SidebarGroupLabel>
        <SidebarGroupContent>
          <SidebarMenu>
            {board.views.map((v) => {
              const Icon = VIEW_ICON[v.icon]
              const active = v.id === view
              const count = viewCount(board, v)
              const item = (
                <>
                  <SidebarMenuButton
                    isActive={active}
                    tooltip={v.name}
                    className={count ? "pe-8" : undefined}
                    render={<Link href={href("view", v.id)} aria-current={active ? "page" : undefined} />}
                  >
                    <Icon aria-hidden="true" />
                    <span>{v.name}</span>
                  </SidebarMenuButton>
                  {count ? <SidebarMenuBadge>{count}</SidebarMenuBadge> : null}
                </>
              )
              return v.icon === "saved" ? (
                <ContextMenu key={v.id}>
                  <ContextMenuTrigger render={<SidebarMenuItem />}>{item}</ContextMenuTrigger>
                  <ContextMenuContent>
                    <ContextMenuItem
                      variant="destructive"
                      onClick={() => {
                        deleteView.mutate(v.id)
                        if (active) go("view", null)
                      }}
                    >
                      Delete view
                    </ContextMenuItem>
                  </ContextMenuContent>
                </ContextMenu>
              ) : (
                <SidebarMenuItem key={v.id}>{item}</SidebarMenuItem>
              )
            })}
          </SidebarMenu>
        </SidebarGroupContent>
      </SidebarGroup>

      <SidebarGroup>
        <SidebarGroupLabel>Projects</SidebarGroupLabel>
        <SidebarGroupContent>
          <SidebarMenu>
            {board.projects.map((p) => {
              const active = p.id === project
              return (
                <ContextMenu key={p.id}>
                  <ContextMenuTrigger render={<SidebarMenuItem />}>
                    <SidebarMenuButton
                      isActive={active}
                      tooltip={`${p.name}: ${p.status}`}
                      className="h-auto items-start py-1.5"
                      render={<Link href={href("project", active ? null : p.id)} aria-current={active ? "true" : undefined} />}
                    >
                      <ProjectDot color={p.color} className="mt-1.5 size-2" />
                      <span className="flex min-w-0 flex-1 flex-col group-data-[collapsible=icon]:hidden">
                        <span className="truncate">{p.name}</span>
                        <span className="truncate text-xs text-muted-foreground">{p.status}</span>
                      </span>
                      {p.folder && (
                        <PlayCircle
                          aria-hidden="true"
                          data-testid="has-folder"
                          className="mt-0.5 text-muted-foreground group-data-[collapsible=icon]:hidden"
                        />
                      )}
                    </SidebarMenuButton>
                  </ContextMenuTrigger>
                  <ContextMenuContent>
                    <ContextMenuItem onClick={later("Project settings")}>Project settings…</ContextMenuItem>
                    <ContextMenuItem onClick={later("Show in Finder")}>Show in Finder</ContextMenuItem>
                    <ContextMenuSeparator />
                    <ContextMenuItem onClick={later("Archive")}>Archive</ContextMenuItem>
                  </ContextMenuContent>
                </ContextMenu>
              )
            })}
          </SidebarMenu>
        </SidebarGroupContent>
      </SidebarGroup>

      <SidebarGroup>
        <SidebarGroupLabel>Templates</SidebarGroupLabel>
        <SidebarGroupContent>
          {board.templates.length === 0 ? (
            <p className="px-2 text-xs text-muted-foreground group-data-[collapsible=icon]:hidden">
              Save a task as a template: the <Copy aria-hidden="true" className="inline size-3 align-[-1px]" /> in its inspector, or right-click a card.
            </p>
          ) : (
            <SidebarMenu>
              {board.templates.map((t) => (
                <ContextMenu key={t.id}>
                  <ContextMenuTrigger render={<SidebarMenuItem />}>
                    <SidebarMenuButton tooltip={t.name} className="pe-12 text-muted-foreground" onClick={() => fromTemplate(t)}>
                      <Copy aria-hidden="true" />
                      <span>{t.name}</span>
                    </SidebarMenuButton>
                    <SidebarMenuBadge>{t.estimate}</SidebarMenuBadge>
                  </ContextMenuTrigger>
                  <ContextMenuContent>
                    <ContextMenuItem onClick={() => fromTemplate(t)}>Add to Intake</ContextMenuItem>
                    <ContextMenuItem variant="destructive" onClick={later("Deleting a template")}>
                      Delete template
                    </ContextMenuItem>
                  </ContextMenuContent>
                </ContextMenu>
              ))}
            </SidebarMenu>
          )}
        </SidebarGroupContent>
      </SidebarGroup>

      <SidebarGroup className="mt-auto">
        <SidebarGroupContent>
          <p className="px-2 pb-2 text-xs text-muted-foreground group-data-[collapsible=icon]:hidden">“Waiting on you” moved: it is the Inbox now.</p>
          <SidebarMenu>
            <SidebarMenuItem>
              <SidebarMenuButton tooltip="New project" onClick={() => go("new", "project")} className="justify-center border bg-background">
                <FolderPlus aria-hidden="true" />
                <span>New project</span>
              </SidebarMenuButton>
            </SidebarMenuItem>
          </SidebarMenu>
        </SidebarGroupContent>
      </SidebarGroup>
    </>
  )
}
