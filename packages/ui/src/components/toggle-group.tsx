"use client";

import { ToggleGroup as ToggleGroupPrimitive } from "@ui-sdk/react/toggle";
import React from "react";
import type { VariantProps } from "tailwind-variants";
import { cn } from "@hardness/ui/lib/utils";
import {
  Toggle,
  type ToggleProps,
  type toggleVariants,
} from "@hardness/ui/components/toggle";

const ToggleGroupContext = React.createContext<
  VariantProps<typeof toggleVariants> & {
    orientation?: "horizontal" | "vertical";
    spacing?: number;
  }
>({
  orientation: "horizontal",
  spacing: 2,
});

export type ToggleGroupProps<T extends string = string> = Omit<
  React.ComponentProps<typeof ToggleGroupPrimitive<T>>,
  "className" | "children" | "style"
> &
  VariantProps<typeof toggleVariants> & {
    children?: React.ReactNode;
    className?: string;
    /** The other bases' name for `loop`. */
    loopFocus?: boolean;
    orientation?: "horizontal" | "vertical";
    /**
     * The gap between items, in spacing units. At `0` they join into one bar.
     */
    spacing?: number;
    style?: React.CSSProperties;
  };

export const ToggleGroup = <T extends string = string>(
  props: ToggleGroupProps<T>
) => {
  const {
    className,
    // No defaults: an item's own `variant` and `size` apply unless the group
    // sets them (the items default to `default` and `md`).
    variant,
    size,
    spacing = 2,
    orientation = "horizontal",
    loopFocus,
    loop = loopFocus,
    children,
    style,
    ...rest
  } = props;

  return (
    <ToggleGroupPrimitive<T>
      className={cn(
        "rounded-lg data-[size=sm]:rounded-[min(var(--radius-md),10px)] group/toggle-group flex w-fit flex-row items-center gap-[--spacing(var(--gap))] data-vertical:flex-col data-vertical:items-stretch",
        className
      )}
      data-size={size}
      data-spacing={spacing}
      data-variant={variant}
      loop={loop}
      orientation={orientation}
      style={
        {
          ...style,
          "--gap": spacing,
        } as React.CSSProperties
      }
      {...rest}
    >
      <ToggleGroupContext.Provider
        value={{ orientation, size, spacing, variant }}
      >
        {children}
      </ToggleGroupContext.Provider>
    </ToggleGroupPrimitive>
  );
};

export const ToggleGroupItem = (props: ToggleProps) => {
  const {
    className,
    children,
    variant = "default",
    size = "md",
    ...rest
  } = props;
  const context = React.useContext(ToggleGroupContext);
  const resolvedVariant = context.variant || variant;
  const resolvedSize = context.size || size;

  return (
    <Toggle
      className={cn(
        "group-data-[spacing=0]/toggle-group:rounded-none group-data-[spacing=0]/toggle-group:px-2 group-data-[spacing=0]/toggle-group:has-data-[icon=inline-end]:pe-1.5 group-data-[spacing=0]/toggle-group:has-data-[icon=inline-start]:ps-1.5 group-data-horizontal/toggle-group:data-[spacing=0]:first:rounded-s-lg group-data-vertical/toggle-group:data-[spacing=0]:first:rounded-t-lg group-data-horizontal/toggle-group:data-[spacing=0]:last:rounded-e-lg group-data-vertical/toggle-group:data-[spacing=0]:last:rounded-b-lg shrink-0 focus:z-10 focus-visible:z-10 group-data-horizontal/toggle-group:data-[spacing=0]:data-[variant=outline]:border-s-0 group-data-vertical/toggle-group:data-[spacing=0]:data-[variant=outline]:border-t-0 group-data-horizontal/toggle-group:data-[spacing=0]:data-[variant=outline]:first:border-s group-data-vertical/toggle-group:data-[spacing=0]:data-[variant=outline]:first:border-t",
        className
      )}
      data-size={resolvedSize}
      data-spacing={context.spacing}
      data-variant={resolvedVariant}
      size={resolvedSize}
      variant={resolvedVariant}
      {...rest}
    >
      {children}
    </Toggle>
  );
};
