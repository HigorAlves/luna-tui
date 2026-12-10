"use client";

import {
  type NumberFormat,
  ProgressIndicator as ProgressIndicatorPrimitive,
  ProgressLabel as ProgressLabelPrimitive,
  Progress as ProgressPrimitive,
  ProgressTrack as ProgressTrackPrimitive,
  ProgressValue as ProgressValuePrimitive,
} from "@ui-sdk/react/progress";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

/** UI SDK takes one locale tag; the other bases take any `Intl` locale. */
const localeTag = (locale: Intl.LocalesArgument): string | undefined => {
  const first = Array.isArray(locale) ? locale[0] : locale;
  return first === undefined ? undefined : String(first);
};

export type ProgressProps = WithClassName<
  Omit<
    React.ComponentProps<typeof ProgressPrimitive>,
    "value" | "locale" | "format"
  >
> & {
  /**
   * How the value reads, for screen readers and `ProgressValue`:
   * `Intl.NumberFormat` options, or a function of the value.
   */
  format?: NumberFormat;
  /**
   * The text screen readers hear for the value, from the formatted value and
   * the value itself (null while indeterminate).
   */
  getAriaValueText?: (formattedValue: string, value: number | null) => string;
  /** The locale the value is formatted in. Defaults to the page's `lang`. */
  locale?: Intl.LocalesArgument;
  /** How far the task has come. `null` while how far is unknown. */
  value: number | null;
};

export const Progress = (props: ProgressProps) => {
  const {
    className,
    children,
    value,
    locale,
    getAriaValueText,
    getValueLabel,
    "aria-valuetext": ariaValueText,
    ...rest
  } = props;

  return (
    <ProgressPrimitive
      className={cn("flex flex-wrap gap-3", className)}
      getValueLabel={
        ariaValueText === undefined
          ? (getValueLabel ??
            (getAriaValueText &&
              ((current, details) =>
                getAriaValueText(details.formatted, current))))
          : () => ariaValueText
      }
      locale={locale === undefined ? undefined : localeTag(locale)}
      value={value}
      {...rest}
    >
      {children}
      <ProgressTrack>
        <ProgressIndicator />
      </ProgressTrack>
    </ProgressPrimitive>
  );
};

export const ProgressTrack = (
  props: WithClassName<React.ComponentProps<typeof ProgressTrackPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <ProgressTrackPrimitive
      className={cn(
        "bg-muted h-1 rounded-full relative flex w-full items-center overflow-x-hidden",
        className
      )}
      {...rest}
    />
  );
};

export const ProgressIndicator = (
  props: WithClassName<React.ComponentProps<typeof ProgressIndicatorPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <ProgressIndicatorPrimitive
      className={cn(
        "bg-primary h-full transition-all",
        // With a `null` value, the indicator has no width. A full, pulsing
        // fill reads as neither empty nor done. The pulse is a fade, not
        // movement, and the only thing telling this state from a full bar, so
        // it keeps running under reduced motion.
        "data-indeterminate:w-full data-indeterminate:animate-pulse",
        className
      )}
      {...rest}
    />
  );
};

export const ProgressRange = ProgressIndicator;

export const ProgressLabel = (
  props: WithClassName<React.ComponentProps<typeof ProgressLabelPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <ProgressLabelPrimitive
      className={cn("text-sm font-medium", className)}
      {...rest}
    />
  );
};

export type ProgressValueProps = Omit<
  React.ComponentProps<typeof ProgressValuePrimitive>,
  "className" | "children"
> & {
  /**
   * Replaces the formatted value: a node, or a function of the formatted
   * value (`"indeterminate"` while indeterminate) and the value.
   */
  children?:
    | React.ReactNode
    | ((
        formattedValue: string | null,
        value: number | null
      ) => React.ReactNode);
  className?: string;
};

export const ProgressValue = (props: ProgressValueProps) => {
  const { className, children, ...rest } = props;
  const content: React.ComponentProps<
    typeof ProgressValuePrimitive
  >["children"] =
    typeof children === "function"
      ? (state) =>
          children(
            state.status === "indeterminate" ? "indeterminate" : state.text,
            state.value
          )
      : children;

  return (
    <ProgressValuePrimitive
      className={cn("text-muted-foreground ms-auto text-sm tabular-nums", className)}
      {...rest}
    >
      {content}
    </ProgressValuePrimitive>
  );
};
