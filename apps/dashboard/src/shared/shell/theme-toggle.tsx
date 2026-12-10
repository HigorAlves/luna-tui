"use client"

import { Button } from "@hardness/ui/components/button"
import { Moon, Sun } from "lucide-react"
import { useTheme } from "next-themes"

/**
 * Flips light and dark. The theme is unknown on the server, so nothing rendered may depend on it:
 * the label is fixed and the icon swaps with the `dark:` variant, not with `resolvedTheme`.
 */
export function ThemeToggle() {
  const { resolvedTheme, setTheme } = useTheme()
  return (
    <Button
      variant="ghost"
      size="icon"
      aria-label="Toggle theme"
      onClick={() => setTheme(resolvedTheme === "dark" ? "light" : "dark")}
    >
      <Sun aria-hidden="true" className="hidden dark:block" />
      <Moon aria-hidden="true" className="dark:hidden" />
    </Button>
  )
}
