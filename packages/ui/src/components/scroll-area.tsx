import {
  ScrollAreaContent,
  ScrollAreaCorner,
  ScrollArea as ScrollAreaPrimitive,
  ScrollAreaScrollbar,
  ScrollAreaThumb,
  ScrollAreaViewport,
} from "@ui-sdk/react/scroll-area";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

export type ScrollAreaProps = WithClassName<
  React.ComponentProps<typeof ScrollAreaPrimitive>
>;

export const ScrollArea = (props: ScrollAreaProps) => {
  const { className, children, type = "auto", ...rest } = props;
  // shadcn/ui's markup puts an extra `<ScrollBar>` among the children; UI SDK
  // places scrollbars against the root, so they move out of the viewport.
  const bars: React.ReactNode[] = [];
  const content: React.ReactNode[] = [];
  React.Children.forEach(children, (child) => {
    if (React.isValidElement(child) && child.type === ScrollBar) {
      bars.push(child);
    } else {
      content.push(child);
    }
  });

  return (
    <ScrollAreaPrimitive
      className={cn("relative flex flex-col", className)}
      type={type}
      {...rest}
    >
      <ScrollAreaViewport className="size-full min-h-0 rounded-[inherit] outline-none transition-[color,box-shadow] focus-visible:outline-1 focus-visible:ring-[3px] focus-visible:ring-ring/50">
        <ScrollAreaContent>{content}</ScrollAreaContent>
      </ScrollAreaViewport>
      <ScrollBar />
      {bars}
      <ScrollAreaCorner />
    </ScrollAreaPrimitive>
  );
};

export type ScrollBarProps = WithClassName<
  React.ComponentProps<typeof ScrollAreaScrollbar>
>;

export const ScrollBar = (props: ScrollBarProps) => {
  const { className, orientation = "vertical", ...rest } = props;

  return (
    <ScrollAreaScrollbar
      className={cn(
        "data-horizontal:h-2.5 data-horizontal:flex-col data-horizontal:border-t data-horizontal:border-t-transparent data-vertical:h-full data-vertical:w-2.5 data-vertical:border-s data-vertical:border-s-transparent flex touch-none select-none p-px opacity-0 transition-[color,background-color,border-color,opacity] data-visible:opacity-100",
        className
      )}
      orientation={orientation}
      {...rest}
    >
      <ScrollAreaThumb className="rounded-full relative flex-1 bg-border" />
    </ScrollAreaScrollbar>
  );
};
