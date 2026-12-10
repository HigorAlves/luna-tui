"use client";

import {
  DialogBackdrop,
  DialogClose,
  DialogContent,
  DialogDescription,
  Dialog as DialogPrimitive,
  DialogTitle,
  DialogTrigger,
} from "@ui-sdk/react/dialog";
import { XIcon } from "lucide-react";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";
import { usePopupContainer } from "@hardness/ui/lib/preview-frame";
import { Button } from "@hardness/ui/components/button";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

export type SheetProps = React.ComponentProps<typeof DialogPrimitive> & {
  /** The other bases' name for `closeOnOutsidePress={false}`. */
  disablePointerDismissal?: boolean;
};

/**
 * Portals its backdrop and content (to the docs preview, else the body) as
 * the other bases do. A `container` of your own wins; `null` renders in place.
 */
export const Sheet = (props: SheetProps) => {
  const { disablePointerDismissal, closeOnOutsidePress, container, ...rest } =
    props;
  const popup = usePopupContainer(container);

  return popup.withSource(
    <DialogPrimitive
      closeOnOutsidePress={
        disablePointerDismissal === undefined
          ? closeOnOutsidePress
          : !disablePointerDismissal
      }
      container={popup.container}
      {...rest}
    />
  );
};

export const SheetTrigger = DialogTrigger;

export const SheetClose = DialogClose;

/** Kept for the other bases' markup: the sheet already portals its content. */
export const SheetPortal = (props: { children?: React.ReactNode }) => (
  <>{props.children}</>
);

export const SheetOverlay = (
  props: WithClassName<React.ComponentProps<typeof DialogBackdrop>>
) => {
  const { className, ...rest } = props;

  return (
    <DialogBackdrop
      className={cn(
        "bg-black/10 supports-backdrop-filter:backdrop-blur-xs fixed inset-0 z-50 transition-opacity duration-150 data-ending-style:opacity-0 data-starting-style:opacity-0",
        className
      )}
      {...rest}
    />
  );
};

interface SheetContentProps
  extends WithClassName<React.ComponentProps<typeof DialogContent>> {
  /**
   * Show close button at the top right corner
   *
   * @default true
   */
  showCloseButton?: boolean;
  /**
   * Edge of the screen where the sheet appears.
   *
   * @default "right"
   */
  side?: "top" | "right" | "bottom" | "left";
  /**
   * Draw the dimmed backdrop. Turn it off for a panel beside the page (with `modal={false}` on the Sheet).
   *
   * @default true
   */
  showOverlay?: boolean;
}

export const SheetContent = (props: SheetContentProps) => {
  const {
    className,
    children,
    side = "right",
    showCloseButton = true,
    showOverlay = true,
    ...rest
  } = props;

  return (
    <>
      {showOverlay ? <SheetOverlay /> : null}
      <DialogContent
        className={cn(
          "bg-popover text-popover-foreground fixed z-50 flex flex-col gap-4 bg-clip-padding text-sm shadow-lg transition duration-200 ease-in-out data-[side=bottom]:inset-x-0 data-[side=bottom]:bottom-0 data-[side=bottom]:h-auto data-[side=bottom]:border-t data-[side=left]:inset-y-0 data-[side=left]:left-0 data-[side=left]:h-full data-[side=left]:w-3/4 data-[side=left]:border-r data-[side=right]:inset-y-0 data-[side=right]:right-0 data-[side=right]:h-full data-[side=right]:w-3/4 data-[side=right]:border-l data-[side=top]:inset-x-0 data-[side=top]:top-0 data-[side=top]:h-auto data-[side=top]:border-b data-[side=left]:sm:max-w-sm data-[side=right]:sm:max-w-sm outline-none data-[side=left]:data-ending-style:translate-x-[-2.5rem] data-[side=left]:data-starting-style:translate-x-[-2.5rem] data-[side=right]:data-ending-style:translate-x-[2.5rem] data-[side=right]:data-starting-style:translate-x-[2.5rem] data-[side=bottom]:data-ending-style:translate-y-[2.5rem] data-[side=bottom]:data-starting-style:translate-y-[2.5rem] data-[side=top]:data-ending-style:translate-y-[-2.5rem] data-[side=top]:data-starting-style:translate-y-[-2.5rem] data-ending-style:opacity-0 data-starting-style:opacity-0",
          className
        )}
        data-side={side}
        {...rest}
      >
        {children}
        {showCloseButton ? (
          <SheetClose
            render={
              <Button
                className="absolute end-3 top-3 z-10"
                size="icon-sm"
                variant="ghost"
              />
            }
          >
            <XIcon aria-hidden="true" />
            <span className="sr-only">Close</span>
          </SheetClose>
        ) : null}
      </DialogContent>
    </>
  );
};

interface SheetHeaderProps extends React.ComponentProps<"div"> {
  /**
   * The description of the sheet
   */
  description?: string;
  /**
   * The title of the sheet
   */
  title?: string;
}

export const SheetHeader = (props: SheetHeaderProps) => {
  const { className, title, description, children, ...rest } = props;

  return (
    <div
      className={cn("gap-0.5 p-4 flex flex-col", className)}
      data-slot="sheet-header"
      {...rest}
    >
      {title ? <SheetTitle>{title}</SheetTitle> : null}
      {description ? <SheetDescription>{description}</SheetDescription> : null}
      {!title && typeof children === "string" ? (
        <SheetTitle>{children}</SheetTitle>
      ) : (
        children
      )}
    </div>
  );
};

export const SheetFooter = (props: React.ComponentProps<"div">) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn("gap-2 p-4 mt-auto flex flex-col", className)}
      data-slot="sheet-footer"
      {...rest}
    />
  );
};

export const SheetTitle = (
  props: WithClassName<React.ComponentProps<typeof DialogTitle>>
) => {
  const { className, ...rest } = props;

  return (
    <DialogTitle
      className={cn("text-foreground text-base font-medium font-heading", className)}
      {...rest}
    />
  );
};

export const SheetDescription = (
  props: WithClassName<React.ComponentProps<typeof DialogDescription>>
) => {
  const { className, ...rest } = props;

  return (
    <DialogDescription
      className={cn("text-muted-foreground text-sm", className)}
      {...rest}
    />
  );
};
