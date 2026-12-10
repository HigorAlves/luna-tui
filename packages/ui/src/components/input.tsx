"use client";

import { Input as InputPrimitive } from "@ui-sdk/react/input";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";

export type InputProps = Omit<
  React.ComponentProps<typeof InputPrimitive>,
  "className" | "value" | "defaultValue"
> & {
  className?: string;
  /** The value, for a controlled field. A number is written as its text, as a native input does. */
  value?: string | number;
  /** The value it starts with. A form reset returns here. */
  defaultValue?: string | number;
};

const asText = (value: string | number | undefined) =>
  value === undefined ? undefined : String(value);

/** The input's look, for another control drawn as one, like a combobox's input. */
export const inputClassName =
  "dark:bg-input/30 border-input focus-visible:border-ring focus-visible:ring-ring/50 aria-invalid:ring-destructive/20 dark:aria-invalid:ring-destructive/40 aria-invalid:border-destructive dark:aria-invalid:border-destructive/50 disabled:bg-input/50 dark:disabled:bg-input/80 h-8 rounded-lg border bg-transparent px-2.5 py-1 text-base transition-colors file:h-6 file:text-sm file:font-medium focus-visible:ring-3 aria-invalid:ring-3 md:text-sm w-full min-w-0 outline-none file:inline-flex file:border-0 file:bg-transparent file:text-foreground placeholder:text-muted-foreground disabled:pointer-events-none disabled:cursor-not-allowed disabled:opacity-50";

export const Input = (props: InputProps) => {
  const { className, type = "text", value, defaultValue, ...rest } = props;

  return (
    <InputPrimitive
      className={cn(inputClassName, className)}
      defaultValue={asText(defaultValue)}
      type={type}
      value={asText(value)}
      {...rest}
    />
  );
};
