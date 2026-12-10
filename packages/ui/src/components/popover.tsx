"use client";

import {
  PopoverClose as PopoverClosePrimitive,
  PopoverContent as PopoverContentPrimitive,
  PopoverDescription as PopoverDescriptionPrimitive,
  Popover as PopoverPrimitive,
  PopoverTitle as PopoverTitlePrimitive,
  PopoverTrigger as PopoverTriggerPrimitive,
} from "@ui-sdk/react/popover";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";
import { usePopupContainer } from "@hardness/ui/lib/preview-frame";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

type ContentSide = NonNullable<
  React.ComponentProps<typeof PopoverContentPrimitive>["side"]
>;

/** UI SDK's logical sides are `start` and `end`; the other bases' names map onto them. */
type PopoverSide = ContentSide | "inline-start" | "inline-end";

const logicalSide = (side: PopoverSide): ContentSide => {
  if (side === "inline-start") {
    return "start";
  }
  if (side === "inline-end") {
    return "end";
  }
  return side;
};

/**
 * Portals its content (to the docs preview, else the body) as the other
 * bases do. A `container` of your own wins; `null` renders in place.
 */
export const Popover = (
  props: React.ComponentProps<typeof PopoverPrimitive>
) => {
  const { container, ...rest } = props;
  const popup = usePopupContainer(container);

  return popup.withSource(
    <PopoverPrimitive container={popup.container} {...rest} />
  );
};

export const PopoverTrigger = PopoverTriggerPrimitive;

type PopoverContentProps = WithClassName<
  Omit<React.ComponentProps<typeof PopoverContentPrimitive>, "side">
> & {
  side?: PopoverSide;
};

export const PopoverContent = (props: PopoverContentProps) => {
  const {
    className,
    align = "center",
    alignOffset = 0,
    side = "bottom",
    sideOffset = 4,
    ...rest
  } = props;

  return (
    <PopoverContentPrimitive
      align={align}
      alignOffset={alignOffset}
      className={cn(
        "bg-popover text-popover-foreground data-open:animate-in data-closed:animate-out data-closed:fade-out-0 data-open:fade-in-0 data-closed:zoom-out-95 data-open:zoom-in-95 data-[side=bottom]:slide-in-from-top-2 data-[side=left]:slide-in-from-right-2 data-[side=right]:slide-in-from-left-2 data-[side=top]:slide-in-from-bottom-2 ring-foreground/10 flex flex-col gap-2.5 rounded-lg p-2.5 text-sm shadow-md ring-1 duration-100 data-[side=inline-start]:slide-in-from-end-2 data-[side=inline-end]:slide-in-from-start-2 z-50 w-72 max-w-[calc(100vw-2rem)] origin-(--transform-origin) outline-hidden",
        className
      )}
      side={logicalSide(side)}
      sideOffset={sideOffset}
      {...rest}
    />
  );
};

export const PopoverHeader = (props: React.ComponentProps<"div">) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn("flex flex-col gap-0.5 text-sm", className)}
      data-slot="popover-header"
      {...rest}
    />
  );
};

export const PopoverTitle = (
  props: WithClassName<React.ComponentProps<typeof PopoverTitlePrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <PopoverTitlePrimitive
      className={cn("font-medium", className)}
      {...rest}
    />
  );
};

export const PopoverDescription = (
  props: WithClassName<React.ComponentProps<typeof PopoverDescriptionPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <PopoverDescriptionPrimitive
      className={cn("text-muted-foreground", className)}
      {...rest}
    />
  );
};

export const PopoverClose = PopoverClosePrimitive;
