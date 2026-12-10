import { Separator as SeparatorPrimitive } from "@ui-sdk/react/separator";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";

export type SeparatorProps = Omit<
  React.ComponentProps<typeof SeparatorPrimitive>,
  "className"
> & {
  className?: string;
};

export const Separator = (props: SeparatorProps) => {
  const { className, orientation = "horizontal", ...rest } = props;

  return (
    <SeparatorPrimitive
      className={cn(
        "shrink-0 bg-border data-horizontal:h-px data-horizontal:w-full data-vertical:w-px data-vertical:self-stretch",
        orientation === "horizontal" && "h-px w-full",
        orientation === "vertical" && "h-full w-px",
        className
      )}
      orientation={orientation}
      {...rest}
    />
  );
};
