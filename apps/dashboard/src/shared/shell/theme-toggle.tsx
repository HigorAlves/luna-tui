"use client"

import { AnimatedThemeToggler } from "@hardness/ui/components/animated-theme-toggler"
import { buttonVariants } from "@hardness/ui/components/button"
import { useTheme } from "next-themes"
import { useHydrated } from "@/shared/hooks/use-hydrated"
import { useReducedMotion } from "@/shared/hooks/use-reduced-motion"

/**
 * Magic UI's animated theme toggler: the new theme spreads in a circle from the button (View Transitions),
 * instantly under Reduce Motion. The theme is unknown on the server, so until hydration ends the icon is
 * hidden and no theme is passed; next-themes owns persistence.
 */
export function ThemeToggle() {
  const { resolvedTheme, setTheme } = useTheme()
  const hydrated = useHydrated()
  const reducedMotion = useReducedMotion()
  const theme = hydrated && (resolvedTheme === "dark" || resolvedTheme === "light") ? resolvedTheme : undefined

  return (
    <AnimatedThemeToggler
      theme={theme}
      onThemeChange={setTheme}
      duration={reducedMotion ? 0 : 450}
      className={buttonVariants({
        variant: "ghost",
        size: "icon",
        className: theme ? undefined : "[&_svg]:invisible",
      })}
    />
  )
}
