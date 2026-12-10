"use client";

import {
  SegmentedControlIndicator,
  SegmentedControlItem,
  SegmentedControl as SegmentedControlPrimitive,
} from "@ui-sdk/react/segmented-control";
import {
  type ComponentProps,
  createContext,
  type ReactNode,
  useContext,
  useState,
} from "react";
import { cn } from "@hardness/ui/lib/utils";

type Orientation = "horizontal" | "vertical";

interface SegmentStore {
  disabled: boolean;
  orientation: Orientation;
  value: string | null;
}

const SegmentContext = createContext<SegmentStore>({
  disabled: false,
  orientation: "horizontal",
  value: null,
});

/** The group's value, orientation and disabled state, for parts of your own. */
export const useSegmentGroup = () => useContext(SegmentContext);

interface SegmentGroupProps
  extends Omit<
    ComponentProps<typeof SegmentedControlPrimitive<string>>,
    "children" | "className" | "defaultValue" | "onValueChange" | "value"
  > {
  children?: ReactNode;
  className?: string;
  defaultValue?: string;
  disabled?: boolean;
  onValueChange?: (details: { value: string | null }) => void;
  orientation?: Orientation;
  value?: string | null;
  variant?: "default" | "underline";
}

export const SegmentGroup = (props: SegmentGroupProps) => {
  const {
    children,
    className,
    defaultValue,
    disabled = false,
    onValueChange,
    orientation = "horizontal",
    value,
    variant = "default",
    ...rest
  } = props;
  // Mirrors the uncontrolled value for `useSegmentGroup`.
  const [uncontrolled, setUncontrolled] = useState<string | null>(
    defaultValue ?? null
  );
  const current = value === undefined ? uncontrolled : value;

  return (
    <SegmentContext.Provider value={{ disabled, orientation, value: current }}>
      <SegmentedControlPrimitive
        {...rest}
        className={cn(
          "group/segment-group relative",
          "flex gap-2",
          "isolate",
          "data-[orientation=vertical]:flex-col",
          "data-[variant=underline]:gap-1 data-[variant=underline]:border-input",
          "data-[orientation=horizontal]:data-[variant=underline]:border-b",
          "data-[orientation=vertical]:data-[variant=underline]:border-l",
          className
        )}
        data-variant={variant}
        defaultValue={defaultValue}
        disabled={disabled}
        onValueChange={(next) => {
          setUncontrolled(next);
          onValueChange?.({ value: next });
        }}
        orientation={orientation}
        value={value}
      >
        <SegmentGroupIndicator />
        {children}
      </SegmentedControlPrimitive>
    </SegmentContext.Provider>
  );
};

interface SegmentGroupItemProps
  extends Omit<
    ComponentProps<typeof SegmentedControlItem>,
    "children" | "className" | "value"
  > {
  children?: ReactNode;
  className?: string;
  disabled?: boolean;
  value: string;
}

export const SegmentGroupItem = (props: SegmentGroupItemProps) => {
  const { children, className, ...rest } = props;
  const store = useSegmentGroup();

  return (
    <SegmentedControlItem
      {...rest}
      className={cn(
        "relative",
        "cursor-pointer",
        // A <button> here, where the other bases render a <span>: start-aligned
        // text, as theirs is, rather than a button's centered text.
        "text-start",
        "data-[orientation=vertical]:w-full data-[orientation=vertical]:justify-start",
        "rounded-[inherit] border border-transparent",
        "outline-none focus-visible:border-primary focus-visible:ring-[3px] focus-visible:ring-ring/32",
        "data-disabled:pointer-events-none data-disabled:opacity-64",
        className
      )}
      data-orientation={store.orientation}
    >
      {children}
    </SegmentedControlItem>
  );
};

export const SegmentGroupItemText = (props: {
  children?: ReactNode;
  className?: string;
}) => {
  const { className, children } = props;

  return (
    <span
      className={cn("relative z-1", className)}
      data-slot="segment-group-item-text"
    >
      {children}
    </span>
  );
};

export const SegmentGroupIndicator = (props: { className?: string }) => {
  const { className } = props;
  const { disabled } = useSegmentGroup();

  return (
    <SegmentedControlIndicator
      className={cn(
        // UI SDK measures the checked item into its own variables; these
        // names are the ones the other bases' classes read.
        "[--height:var(--segmented-control-indicator-height,0px)] [--left:var(--segmented-control-indicator-left,0px)] [--top:var(--segmented-control-indicator-top,0px)] [--width:var(--segmented-control-indicator-width,0px)]",
        "absolute top-(--top) left-(--left) z-0",
        "h-(--height) w-(--width)",
        "rounded-[inherit]",
        "bg-input",
        // A disabled group dims its items and this, not itself, so an item
        // isn't dimmed twice.
        "data-disabled:opacity-64",
        "transition-[width,height,left,top] duration-150 ease-out",
        "[transition-property:var(--transition-property,width,height,left,top)]",
        "group-data-[variant=underline]/segment-group:bg-primary",
        "data-[orientation=horizontal]:group-data-[variant=underline]/segment-group:top-[calc(var(--top)+var(--height)-1px)]",
        "data-[orientation=vertical]:group-data-[variant=underline]/segment-group:right-[calc(var(--left)+var(--width)-1px)]",
        "data-[orientation=vertical]:group-data-[variant=underline]/segment-group:-translate-x-px",
        "data-[orientation=horizontal]:group-data-[variant=underline]/segment-group:h-0.5",
        "data-[orientation=vertical]:group-data-[variant=underline]/segment-group:w-0.5",
        "motion-reduce:transition-none!",
        // UI SDK marks its first placement `none` (no move to animate)
        // and sets `data-visible` once it has measured the checked item.
        "data-[activation-direction=none]:transition-none",
        "not-data-visible:invisible",
        className
      )}
      data-disabled={disabled || undefined}
      // Demos style it by this slot; core finds the indicator by its element.
      render={<span data-slot="segment-group-indicator" />}
    />
  );
};
