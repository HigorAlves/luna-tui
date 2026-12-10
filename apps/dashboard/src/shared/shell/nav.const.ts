import { GitPullRequest, KanbanSquare, type LucideIcon, Plug, Settings, Ticket } from "lucide-react"

export interface NavItem {
  title: string
  href: string
  icon: LucideIcon
}

export interface NavSection {
  label: string
  items: NavItem[]
}

/** The sidebar's screens, in order. Each route is `src/app/dashboard/<segment>/page.tsx`. */
export const NAV_SECTIONS: NavSection[] = [
  {
    label: "Workspace",
    items: [
      { title: "Board", href: "/dashboard/board", icon: KanbanSquare },
      { title: "Git", href: "/dashboard/git", icon: GitPullRequest },
      { title: "Jira", href: "/dashboard/jira", icon: Ticket },
    ],
  },
  {
    label: "Configure",
    items: [
      { title: "Integrations", href: "/dashboard/integrations", icon: Plug },
      { title: "Settings", href: "/dashboard/settings", icon: Settings },
    ],
  },
]

/** The nav item a path belongs to: itself or any route below it. */
export function navItemFor(pathname: string): NavItem | undefined {
  return NAV_SECTIONS.flatMap((s) => s.items).find(
    (i) => pathname === i.href || pathname.startsWith(`${i.href}/`),
  )
}
