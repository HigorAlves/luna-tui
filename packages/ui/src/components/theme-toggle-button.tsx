"use client";

import { MonitorIcon, MoonIcon, SunIcon } from "lucide-react";
import { useState } from "react";
import { cn } from "@hardness/ui/lib/utils";
import { Button, type ButtonProps } from "@hardness/ui/components/button";

/** The themes the button switches between. */
export type ThemeToggleTheme = "dark" | "light" | "system";

export interface ThemeToggleButtonProps extends Omit<ButtonProps, "children"> {
  /**
   * The theme it starts on when you don't pass `theme`.
   *
   * @default "light"
   */
  defaultTheme?: ThemeToggleTheme;
  /**
   * Called with the next theme on every press. This is where you apply it
   * to your page: the button never changes the page's theme itself.
   */
  onThemeChange?: (theme: ThemeToggleTheme) => void;
  /**
   * The Button size; an icon size, since it shows only an icon.
   *
   * @default "icon-md"
   */
  size?: ButtonProps["size"];
  /**
   * Add the system theme to the cycle: light, dark, system, then light
   * again. Without it, the button switches between light and dark.
   *
   * @default false
   */
  system?: boolean;
  /**
   * The theme it shows, when you hold it yourself. Pair it with
   * `onThemeChange`.
   */
  theme?: ThemeToggleTheme;
}

type ClickEvent = Parameters<NonNullable<ButtonProps["onClick"]>>[0];

/** The theme a press switches to. */
const nextTheme = (theme: ThemeToggleTheme, system: boolean) => {
  if (theme === "light") {
    return "dark";
  }
  return theme === "dark" && system ? "system" : "light";
};

/** Each icon turns and grows in when the icon slot's state is its own. */
const ICON =
  "col-start-1 row-start-1 scale-0 opacity-0 transition-[rotate,scale,opacity] duration-300 ease-out motion-reduce:scale-100 motion-reduce:transition-opacity";

/**
 * An icon Button that switches between a light and a dark theme (and,
 * with `system`, the device's own), turning the sun into the moon. The
 * theme is one `data-state` on the icon slot; CSS transitions rotate,
 * scale and fade the icons (only fade with reduced motion). It only
 * reports the next theme: your app applies it.
 */
export const ThemeToggleButton = (props: ThemeToggleButtonProps) => {
  const {
    theme,
    defaultTheme = "light",
    onThemeChange,
    system = false,
    size = "icon-md",
    onClick,
    ...rest
  } = props;
  const [own, setOwn] = useState(defaultTheme);
  const shown = theme ?? own;
  const next = nextTheme(shown, system);

  const click = (event: ClickEvent) => {
    onClick?.(event);
    setOwn(next);
    onThemeChange?.(next);
  };

  return (
    <Button
      aria-label={`Switch to ${next} theme`}
      onClick={click}
      size={size}
      {...rest}
    >
      <span
        aria-hidden="true"
        className="group/theme grid place-items-center"
        data-slot="theme-toggle-button-icon"
        data-state={shown}
      >
        <SunIcon
          className={cn(
            ICON,
            "-rotate-90 group-data-[state=light]/theme:rotate-0 group-data-[state=light]/theme:scale-100 group-data-[state=light]/theme:opacity-100 motion-reduce:rotate-0"
          )}
        />
        <MoonIcon
          className={cn(
            ICON,
            "rotate-90 group-data-[state=dark]/theme:rotate-0 group-data-[state=dark]/theme:scale-100 group-data-[state=dark]/theme:opacity-100 motion-reduce:rotate-0"
          )}
        />
        <MonitorIcon
          className={cn(
            ICON,
            "group-data-[state=system]/theme:scale-100 group-data-[state=system]/theme:opacity-100"
          )}
        />
      </span>
    </Button>
  );
};
