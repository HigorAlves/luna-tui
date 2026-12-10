"use client"

import { ThemeToggleButton, type ThemeToggleTheme } from "@hardness/ui/components/theme-toggle-button"
import { useTheme } from "next-themes"
import { useHydrated } from "@/shared/hooks/use-hydrated"

/**
 * The animated light/dark switch (shadcn.io Theme Toggle Button). The theme is unknown on the server,
 * so until hydration ends the button renders with its icon hidden and no theme; then it shows the
 * browser's theme and the sun turns into the moon from there.
 */
export function ThemeToggle() {
  const { resolvedTheme, setTheme } = useTheme()
  const hydrated = useHydrated()
  const theme = hydrated ? (resolvedTheme as ThemeToggleTheme | undefined) : undefined

  return (
    <ThemeToggleButton
      variant="ghost"
      theme={theme}
      onThemeChange={setTheme}
      className={hydrated ? undefined : "[&_[data-slot=theme-toggle-button-icon]]:invisible"}
    />
  )
}
