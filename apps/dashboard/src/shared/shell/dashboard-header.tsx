"use client"

import { Separator } from "@hardness/ui/components/separator"
import { SidebarTrigger } from "@hardness/ui/components/sidebar"
import { usePathname } from "next/navigation"
import { navItemFor } from "./nav.const"
import { ThemeToggle } from "./theme-toggle"

export function DashboardHeader() {
  const title = navItemFor(usePathname())?.title ?? "Luna"
  return (
    <header className="flex h-14 shrink-0 items-center gap-2 border-b bg-background/80 px-4 backdrop-blur">
      <SidebarTrigger className="-ml-1" />
      <Separator orientation="vertical" className="mx-1 h-4" />
      <h1 className="text-base font-semibold">{title}</h1>
      <div className="ml-auto flex items-center gap-1">
        <ThemeToggle />
      </div>
    </header>
  )
}
