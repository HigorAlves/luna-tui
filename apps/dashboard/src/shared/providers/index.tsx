import { Toaster } from "@hardness/ui/components/sonner"
import type { ReactNode } from "react"
import { QueryProvider } from "./query-provider"
import { ThemeProvider } from "./theme-provider"

export function Providers({ children }: { children: ReactNode }) {
  return (
    <ThemeProvider>
      <QueryProvider>{children}</QueryProvider>
      <Toaster />
    </ThemeProvider>
  )
}
