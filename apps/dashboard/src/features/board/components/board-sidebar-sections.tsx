"use client"

import {
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarMenu,
  SidebarMenuBadge,
  SidebarMenuButton,
  SidebarMenuItem,
} from "@hardness/ui/components/sidebar"
import { Bookmark, Copy, Flag, FolderPlus, LayoutDashboard, type LucideIcon, PlayCircle } from "lucide-react"
import Link from "next/link"
import { usePathname, useRouter, useSearchParams } from "next/navigation"
import { useBoard } from "../hooks/use-board"
import { ProjectDot } from "./project-dot"
import type { BoardView } from "../types"

const VIEW_ICON: Record<BoardView["icon"], LucideIcon> = {
  everything: LayoutDashboard,
  agents: PlayCircle,
  due: Flag,
  saved: Bookmark,
}

/** The board's own sidebar sections, under the main nav: Views, Projects, Templates and New project. Selections live in the URL. */
export function BoardSidebarSections() {
  const { data: board } = useBoard()
  const params = useSearchParams()
  const router = useRouter()
  const pathname = usePathname()
  if (!board) return null

  const view = params.get("view") ?? "everything"
  const project = params.get("project")
  const href = (key: string, value: string | null) => {
    const next = new URLSearchParams(params.toString())
    if (value === null || (key === "view" && value === "everything")) next.delete(key)
    else next.set(key, value)
    const qs = next.toString()
    return qs ? `/dashboard/board?${qs}` : "/dashboard/board"
  }
  const newProject = () => {
    const next = new URLSearchParams(params.toString())
    next.set("new", "project")
    router.replace(`${pathname}?${next.toString()}`, { scroll: false })
  }

  return (
    <>
      <SidebarGroup>
        <SidebarGroupLabel>Views</SidebarGroupLabel>
        <SidebarGroupContent>
          <SidebarMenu>
            {board.views.map((v) => {
              const Icon = VIEW_ICON[v.icon]
              const active = v.id === view
              return (
                <SidebarMenuItem key={v.id}>
                  <SidebarMenuButton isActive={active} tooltip={v.name} render={<Link href={href("view", v.id)} aria-current={active ? "page" : undefined} />}>
                    <Icon aria-hidden="true" />
                    <span>{v.name}</span>
                    <SidebarMenuBadge>{/* the sidebar implementer computes counts */}</SidebarMenuBadge>
                  </SidebarMenuButton>
                </SidebarMenuItem>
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
                <SidebarMenuItem key={p.id}>
                  <SidebarMenuButton
                    isActive={active}
                    tooltip={`${p.name}: ${p.status}`}
                    className="h-auto items-start py-1.5"
                    render={<Link href={href("project", active ? null : p.id)} aria-current={active ? "true" : undefined} />}
                  >
                    <ProjectDot color={p.color} className="mt-1.5 size-2" />
                    <span className="flex min-w-0 flex-col">
                      <span className="truncate">{p.name}</span>
                      <span className="truncate text-xs text-muted-foreground">{p.status}</span>
                    </span>
                  </SidebarMenuButton>
                </SidebarMenuItem>
              )
            })}
          </SidebarMenu>
        </SidebarGroupContent>
      </SidebarGroup>

      {board.templates.length > 0 && (
        <SidebarGroup>
          <SidebarGroupLabel>Templates</SidebarGroupLabel>
          <SidebarGroupContent>
            <SidebarMenu>
              {board.templates.map((t) => (
                <SidebarMenuItem key={t.id}>
                  <SidebarMenuButton tooltip={t.name} className="text-muted-foreground">
                    <Copy aria-hidden="true" />
                    <span>{t.name}</span>
                    <SidebarMenuBadge>{t.estimate}</SidebarMenuBadge>
                  </SidebarMenuButton>
                </SidebarMenuItem>
              ))}
            </SidebarMenu>
          </SidebarGroupContent>
        </SidebarGroup>
      )}

      <SidebarGroup className="mt-auto">
        <SidebarGroupContent>
          <SidebarMenu>
            <SidebarMenuItem>
              <SidebarMenuButton tooltip="New project" onClick={newProject} className="justify-center border bg-background">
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
