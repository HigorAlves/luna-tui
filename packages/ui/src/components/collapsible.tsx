import {
  CollapsiblePanel,
  Collapsible as CollapsiblePrimitive,
  CollapsibleTrigger as CollapsibleTriggerPrimitive,
} from "@ui-sdk/react/collapsible";
import { ChevronDownIcon } from "lucide-react";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

export type CollapsibleProps = WithClassName<
  React.ComponentProps<typeof CollapsiblePrimitive>
>;

export const Collapsible = (props: CollapsibleProps) => {
  const { className, ...rest } = props;

  return (
    <CollapsiblePrimitive
      className={cn("group/collapsible", className)}
      {...rest}
    />
  );
};

export type CollapsibleTriggerProps = WithClassName<
  React.ComponentProps<typeof CollapsibleTriggerPrimitive>
>;

export const CollapsibleTrigger = (props: CollapsibleTriggerProps) => (
  <CollapsibleTriggerPrimitive {...props} />
);

export type CollapsibleContentProps = WithClassName<
  React.ComponentProps<typeof CollapsiblePanel>
> & {
  /** Opens and closes it at once, without the height animation. */
  disableAnimation?: boolean;
};

export const CollapsibleContent = (props: CollapsibleContentProps) => {
  const { className, disableAnimation = false, ...rest } = props;

  // The panel itself animates its height, from UI SDK's measured
  // `--collapsible-panel-height` to 0 and back, as shadcn/ui's does, so its
  // `className` lands on the panel. Put vertical padding, margins and borders
  // on a child: the panel shrinks to a height of 0 and they would show.
  // Closed content stays mounted (hidden), so fields inside keep their
  // values and stay in their form; pass `keepMounted={false}` to drop it.
  return (
    <CollapsiblePanel
      className={cn(
        "overflow-hidden",
        disableAnimation
          ? "transition-none"
          : "h-(--collapsible-panel-height) transition-[height] duration-200 ease-out data-ending-style:h-0 data-starting-style:h-0 motion-reduce:transition-none",
        className
      )}
      keepMounted
      {...rest}
    />
  );
};

export const CollapsibleIndicator = (props: React.ComponentProps<"span">) => {
  const { className, children, ...rest } = props;

  return (
    <span
      className={cn(
        "group-data-open/collapsible:[&_svg]:rotate-180",
        className
      )}
      data-slot="collapsible-indicator"
      {...rest}
    >
      {children ?? (
        <ChevronDownIcon
          aria-hidden="true"
          className="transition-transform duration-200 motion-reduce:transition-none!"
        />
      )}
    </span>
  );
};
