import { Label as LabelPrimitive } from "@ui-sdk/react/label";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";

export type LabelProps = Omit<
  React.ComponentProps<typeof LabelPrimitive>,
  "className" | "children"
> & {
  className?: string;
  children?: React.ReactNode;
};

export const Label = (props: LabelProps) => {
  const { className, ...rest } = props;

  return (
    // UI SDK's label: by `htmlFor` or by wrapping, it names any control, a
    // radio group or a slider too, and a press reaches it.
    <LabelPrimitive
      className={cn(
        "gap-2 text-sm leading-none font-medium group-data-[disabled=true]:opacity-50 peer-disabled:opacity-50 flex select-none items-center peer-disabled:cursor-not-allowed group-data-[disabled=true]:pointer-events-none",
        "peer-data-disabled:cursor-not-allowed peer-data-disabled:opacity-50",
        className
      )}
      {...rest}
    />
  );
};
