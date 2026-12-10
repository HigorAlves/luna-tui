"use client"

import {
  Sidebar,
  SidebarContent,
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarHeader,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarRail,
} from "@hardness/ui/components/sidebar"
import Link from "next/link"
import { BoardSidebarSections } from "@/features/board"
import { usePathname } from "next/navigation"
import { Suspense } from "react"
import { AppBrand } from "./app-brand"
import { NAV_SECTIONS, navItemFor } from "./nav.const"

export function AppSidebar() {
  const current = navItemFor(usePathname())

  return (
    <Sidebar collapsible="icon">
      <SidebarHeader>
        <AppBrand />
      </SidebarHeader>
      <SidebarContent>
        {NAV_SECTIONS.map((section) => (
          <SidebarGroup key={section.label}>
            <SidebarGroupLabel>{section.label}</SidebarGroupLabel>
            <SidebarGroupContent>
              <SidebarMenu>
                {section.items.map((item) => {
                  const active = item.href === current?.href
                  return (
                    <SidebarMenuItem key={item.href}>
                      <SidebarMenuButton
                        isActive={active}
                        tooltip={item.title}
                        render={<Link href={item.href} aria-current={active ? "page" : undefined} />}
                      >
                        <item.icon aria-hidden="true" />
                        <span>{item.title}</span>
                      </SidebarMenuButton>
                    </SidebarMenuItem>
                  )
                })}
              </SidebarMenu>
            </SidebarGroupContent>
          </SidebarGroup>
        ))}
        {current?.href === "/dashboard/board" && (
          // The sections read the URL's search params, which needs its own Suspense boundary to prerender.
          <Suspense>
            <BoardSidebarSections />
          </Suspense>
        )}
      </SidebarContent>
      <SidebarRail />
    </Sidebar>
  )
}
