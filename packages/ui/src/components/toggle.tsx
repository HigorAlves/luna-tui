import { Toggle as TogglePrimitive } from "@ui-sdk/react/toggle";
import type React from "react";
import { tv, type VariantProps } from "tailwind-variants";
import { cn } from "@hardness/ui/lib/utils";

export const toggleVariants = tv({
  base: [
    "hover:text-foreground aria-pressed:bg-muted focus-visible:border-ring focus-visible:ring-ring/50 aria-invalid:ring-destructive/20 dark:aria-invalid:ring-destructive/40 aria-invalid:border-destructive data-[state=on]:bg-muted gap-1 rounded-lg text-sm font-medium transition-all [&_svg:not([class*='size-'])]:size-4 group/toggle inline-flex items-center justify-center whitespace-nowrap outline-none hover:bg-muted focus-visible:ring-[3px] disabled:pointer-events-none disabled:opacity-50 [&_svg]:pointer-events-none [&_svg]:shrink-0",
    // In a group, UI SDK keeps a disabled toggle focusable, with
    // `aria-disabled` in place of the native attribute.
    "aria-disabled:pointer-events-none aria-disabled:opacity-50",
  ],
  defaultVariants: {
    size: "md",
    variant: "default",
  },
  variants: {
    // biome-ignore assist/source/useSortedKeys: size scale sm → lg; md maps to official default
    size: {
      sm: "h-7 min-w-7 rounded-[min(var(--radius-md),12px)] px-2.5 text-[0.8rem] has-data-[icon=inline-end]:pe-1.5 has-data-[icon=inline-start]:ps-1.5 [&_svg:not([class*='size-'])]:size-3.5",
      md: "h-8 min-w-8 px-2.5 has-data-[icon=inline-end]:pe-2 has-data-[icon=inline-start]:ps-2",
      /** shadcn/ui's name for `md`. */
      default: "h-8 min-w-8 px-2.5 has-data-[icon=inline-end]:pe-2 has-data-[icon=inline-start]:ps-2",
      lg: "h-9 min-w-9 px-2.5 has-data-[icon=inline-end]:pe-2 has-data-[icon=inline-start]:ps-2",
    },
    variant: {
      default: "bg-transparent",
      ghost: "bg-transparent",
      outline: "border-input hover:bg-muted border bg-transparent",
    },
  },
});

export interface ToggleProps
  extends Omit<
      React.ComponentProps<typeof TogglePrimitive>,
      "className" | "children"
    >,
    VariantProps<typeof toggleVariants> {
  children?: React.ReactNode;
  className?: string;
}

export const Toggle = (props: ToggleProps) => {
  const { variant = "default", size = "md", className, ...rest } = props;

  return (
    <TogglePrimitive
      className={cn(toggleVariants({ size, variant }), className)}
      {...rest}
    />
  );
};

export const ToggleIndicator = (props: React.ComponentProps<"span">) => {
  const { className, children, ...rest } = props;

  return (
    <span
      className={cn("flex items-center gap-2", className)}
      data-slot="toggle-indicator"
      {...rest}
    >
      {children}
    </span>
  );
};
