import { SidebarInset, SidebarProvider } from "@hardness/ui/components/sidebar"
import type { ReactNode } from "react"
import { AppSidebar, DashboardHeader } from "@/shared/shell"

export default function DashboardLayout({ children }: { children: ReactNode }) {
  return (
    <SidebarProvider>
      <AppSidebar />
      <SidebarInset>
        <DashboardHeader />
        <div className="flex flex-1 flex-col p-6">{children}</div>
      </SidebarInset>
    </SidebarProvider>
  )
}
