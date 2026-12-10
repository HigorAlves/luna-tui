"use client";

import {
  NumberInputControl,
  NumberInputDecrement as NumberInputDecrementPrimitive,
  NumberInputGroup as NumberInputGroupPrimitive,
  NumberInputIncrement as NumberInputIncrementPrimitive,
  NumberInput as NumberInputPrimitive,
  NumberInputScrubArea,
  NumberInputScrubAreaCursor,
} from "@ui-sdk/react/number-input";
import { MinusIcon, MoveHorizontalIcon, PlusIcon } from "lucide-react";
import type React from "react";
import { createContext, useContext, useId } from "react";
import { cn } from "@hardness/ui/lib/utils";
import { buttonVariants } from "@hardness/ui/components/button";
import { FieldLabel } from "@hardness/ui/components/field";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

const NumberInputContext = createContext<{
  inputId?: string;
  invalid?: boolean;
}>({});

const stepperClassName = cn(
  buttonVariants({ variant: "ghost" }),
  "relative h-8 in-data-[size=lg]:h-9 in-data-[size=sm]:h-7",
  "rounded-none",
  "pointer-coarse:after:absolute pointer-coarse:after:size-full pointer-coarse:after:min-h-11 pointer-coarse:after:min-w-11"
);

const isEmpty = (value: number | string | null | undefined) =>
  value === null || value === undefined || value === "";

const toNumber = (value: number | string | null | undefined) => {
  if (isEmpty(value)) {
    return null;
  }
  const next = typeof value === "number" ? value : Number(value);
  return Number.isNaN(next) ? null : next;
};

const toStringValue = (value: number | null) =>
  value === null ? "" : String(value);

type NumberInputPrimitiveProps = React.ComponentProps<
  typeof NumberInputPrimitive
>;

export interface NumberInputProps
  extends Omit<
    WithClassName<NumberInputPrimitiveProps>,
    "defaultValue" | "format" | "onValueChange" | "value" | "wheel"
  > {
  /** Lets the mouse wheel step the value while the input has focus. */
  allowMouseWheel?: boolean;
  defaultValue?: number | string;
  /** How the value shows: `Intl.NumberFormat` options. */
  formatOptions?: Intl.NumberFormatOptions;
  invalid?: boolean;
  onValueChange?: (details: { value: string }) => void;
  /** Base UI's name for `onValueCommit`. */
  onValueCommitted?: NumberInputPrimitiveProps["onValueCommit"];
  size?: "sm" | "md" | "lg";
  value?: number | string;
}

export const NumberInput = (props: NumberInputProps) => {
  const {
    allowMouseWheel,
    className,
    defaultValue,
    formatOptions,
    id,
    invalid,
    onValueChange,
    onValueCommit,
    onValueCommitted,
    size = "md",
    value,
    ...rest
  } = props;
  // The id goes to the input, where the scrubber's label points.
  const fallbackId = useId();
  const inputId = id ?? fallbackId;
  const controlled = value !== undefined;

  return (
    <NumberInputContext.Provider value={{ inputId, invalid }}>
      <NumberInputPrimitive
        className={cn(
          "group/number-field",
          "flex w-full flex-col items-start gap-2",
          "has-data-[slot=number-input-increment]:has-data-[slot=number-input-decrement]:**:data-[slot=number-input-control]:text-center",
          className
        )}
        data-invalid={invalid || undefined}
        data-size={size}
        defaultValue={
          controlled ? undefined : (toNumber(defaultValue) ?? undefined)
        }
        format={formatOptions}
        onValueChange={(next) =>
          onValueChange?.({ value: toStringValue(next) })
        }
        onValueCommit={onValueCommit ?? onValueCommitted}
        value={controlled ? toNumber(value) : undefined}
        wheel={allowMouseWheel}
        {...rest}
      />
    </NumberInputContext.Provider>
  );
};

export const NumberInputGroup = (
  props: WithClassName<React.ComponentProps<typeof NumberInputGroupPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <NumberInputGroupPrimitive
      className={cn(
        "relative",
        "w-full",
        "flex justify-between",
        "bg-transparent dark:bg-input/30",
        "text-base",
        "rounded-lg border border-input shadow-xs/5 ring-ring/32",
        "transition-shadow",
        "focus-within:border-primary focus-within:ring-[3px] focus-within:ring-ring/32",
        "data-disabled:pointer-events-none data-disabled:opacity-64",
        "in-data-invalid:border-destructive in-data-invalid:ring-[3px] in-data-invalid:ring-destructive/24",
        "motion-reduce:transition-none!",
        className
      )}
      {...rest}
    />
  );
};

export const NumberInputDecrement = (
  props: WithClassName<
    React.ComponentProps<typeof NumberInputDecrementPrimitive>
  >
) => {
  const { className, children, ...rest } = props;

  return (
    <NumberInputDecrementPrimitive
      aria-label="Decrement"
      className={cn(
        stepperClassName,
        "rounded-s-[calc(var(--radius-lg)+1px)]",
        className
      )}
      {...rest}
    >
      {children ?? <MinusIcon aria-hidden />}
    </NumberInputDecrementPrimitive>
  );
};

export const NumberInputIncrement = (
  props: WithClassName<
    React.ComponentProps<typeof NumberInputIncrementPrimitive>
  >
) => {
  const { className, children, ...rest } = props;

  return (
    <NumberInputIncrementPrimitive
      aria-label="Increment"
      className={cn(
        stepperClassName,
        "rounded-e-[calc(var(--radius-lg)+1px)]",
        className
      )}
      {...rest}
    >
      {children ?? <PlusIcon aria-hidden />}
    </NumberInputIncrementPrimitive>
  );
};

export const NumberInputInput = (
  props: Omit<React.ComponentProps<typeof NumberInputControl>, "className"> & {
    className?: string;
  }
) => {
  const { className, ...rest } = props;
  const { inputId, invalid } = useContext(NumberInputContext);

  return (
    <NumberInputControl
      // Set only when true: an `aria-invalid` of undefined would also clear
      // the one a Field gives the input.
      {...(invalid ? { "aria-invalid": true } : {})}
      className={cn(
        "dark:bg-input/30 border-input focus-visible:border-ring focus-visible:ring-ring/50 aria-invalid:ring-destructive/20 dark:aria-invalid:ring-destructive/40 aria-invalid:border-destructive dark:aria-invalid:border-destructive/50 disabled:bg-input/50 dark:disabled:bg-input/80 h-8 rounded-lg border bg-transparent px-2.5 py-1 text-base transition-colors file:h-6 file:text-sm file:font-medium focus-visible:ring-3 aria-invalid:ring-3 md:text-sm w-full min-w-0 grow placeholder:text-muted-foreground",
        "h-8 in-data-[size=lg]:h-9 in-data-[size=sm]:h-7",
        "tabular-nums",
        "border-0 bg-transparent shadow-none outline-none ring-0",
        "focus-visible:ring-0",
        className
      )}
      id={inputId}
      {...rest}
    />
  );
};

export const NumberInputScrubber = (
  props: WithClassName<React.ComponentProps<typeof NumberInputScrubArea>>
) => {
  const { className, children, ...rest } = props;
  const { inputId } = useContext(NumberInputContext);

  return (
    <NumberInputScrubArea
      className={cn("flex cursor-ew-resize", className)}
      {...rest}
    >
      <FieldLabel htmlFor={inputId}>{children}</FieldLabel>
      {/* The pointer is locked and hidden while it scrubs: this stands in. */}
      <NumberInputScrubAreaCursor className="drop-shadow-sm">
        <MoveHorizontalIcon aria-hidden className="size-4" />
      </NumberInputScrubAreaCursor>
    </NumberInputScrubArea>
  );
};
