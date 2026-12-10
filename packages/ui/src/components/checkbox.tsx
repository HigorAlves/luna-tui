"use client";

import {
  CheckboxIndicator,
  Checkbox as CheckboxPrimitive,
} from "@ui-sdk/react/checkbox";
import { CheckIcon, MinusIcon } from "lucide-react";
import type React from "react";
import { useState } from "react";
import { cn } from "@hardness/ui/lib/utils";

type CheckboxPrimitiveProps = React.ComponentProps<typeof CheckboxPrimitive>;

type CheckedChangeDetails = Parameters<
  NonNullable<CheckboxPrimitiveProps["onCheckedChange"]>
>[1];

export type CheckboxProps = Omit<
  CheckboxPrimitiveProps,
  "checked" | "defaultChecked" | "onCheckedChange" | "className" | "children"
> & {
  /** Whether it's checked. Pass it to control the checkbox. */
  checked?: boolean;
  className?: string;
  /** Whether it's checked at first, when uncontrolled. A form reset returns to it. */
  defaultChecked?: boolean;
  /** Shows the mixed state (a dash) whatever `checked` is, for a partly checked set. */
  indeterminate?: boolean;
  /** Runs when a press or a form reset wants to change it. */
  onCheckedChange?: (checked: boolean, details: CheckedChangeDetails) => void;
};

export const Checkbox = (props: CheckboxProps) => {
  const {
    checked,
    className,
    defaultChecked,
    indeterminate,
    onCheckedChange,
    ...rest
  } = props;
  // UI SDK keeps the mixed state in `checked` itself. With `indeterminate`
  // the wrapper owns the value, so the checkbox stays controlled throughout.
  const [own, setOwn] = useState(defaultChecked ?? false);
  let value: boolean | "indeterminate" | undefined;
  if (indeterminate) {
    value = "indeterminate";
  } else if (indeterminate !== undefined || checked !== undefined) {
    value = checked ?? own;
  }

  return (
    <CheckboxPrimitive
      checked={value}
      className={cn(
        "border-input dark:bg-input/30 data-checked:bg-primary data-checked:text-primary-foreground dark:data-checked:bg-primary data-checked:border-primary aria-invalid:aria-checked:border-primary aria-invalid:border-destructive dark:aria-invalid:border-destructive/50 focus-visible:border-ring focus-visible:ring-ring/50 aria-invalid:ring-destructive/20 dark:aria-invalid:ring-destructive/40 flex size-4 items-center justify-center rounded-[4px] border transition-colors group-has-disabled/field:opacity-50 focus-visible:ring-3 aria-invalid:ring-3 group-has-[:focus-visible]/field-label:ring-0 group-has-[:focus-visible]/field-label:not-data-checked:border-input group-has-[:focus-visible]/field-label:data-checked:border-primary peer relative shrink-0 outline-none after:absolute after:-inset-x-3 after:-inset-y-2 data-disabled:cursor-not-allowed data-disabled:opacity-50",
        className
      )}
      defaultChecked={defaultChecked}
      onCheckedChange={(next, details) => {
        if (checked === undefined) {
          setOwn(next === true);
        }
        onCheckedChange?.(next === true, details);
      }}
      {...rest}
    >
      <CheckboxIndicator className="[&>svg]:size-3.5 grid place-content-center text-current transition-none">
        {(state) =>
          state.indeterminate ? (
            <MinusIcon aria-hidden="true" />
          ) : (
            <CheckIcon aria-hidden="true" />
          )
        }
      </CheckboxIndicator>
    </CheckboxPrimitive>
  );
};
