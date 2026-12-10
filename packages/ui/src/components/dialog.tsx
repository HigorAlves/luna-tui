"use client";

import {
  DialogBackdrop as DialogBackdropPrimitive,
  DialogClose as DialogClosePrimitive,
  DialogContent as DialogContentPrimitive,
  DialogDescription as DialogDescriptionPrimitive,
  Dialog as DialogPrimitive,
  DialogTitle as DialogTitlePrimitive,
  DialogTrigger as DialogTriggerPrimitive,
} from "@ui-sdk/react/dialog";
import { XIcon } from "lucide-react";
import type React from "react";
import { tv, type VariantProps } from "tailwind-variants";
import { cn } from "@hardness/ui/lib/utils";
import { usePopupContainer } from "@hardness/ui/lib/preview-frame";
import { Button } from "@hardness/ui/components/button";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

/**
 * Portals its backdrop and content (to the docs preview, else the body) as
 * the other bases do. A `container` of your own wins; `null` renders in place.
 */
export const Dialog = (props: React.ComponentProps<typeof DialogPrimitive>) => {
  const { container, ...rest } = props;
  const popup = usePopupContainer(container);

  return popup.withSource(
    <DialogPrimitive container={popup.container} {...rest} />
  );
};

export const DialogTrigger = DialogTriggerPrimitive;

/** Kept for the other bases' markup: the dialog already portals its content. */
export const DialogPortal = (props: { children?: React.ReactNode }) => (
  <>{props.children}</>
);

export const DialogClose = DialogClosePrimitive;

export const dialogOverlayVariants = tv({
  base: "data-open:animate-in data-closed:animate-out data-closed:fade-out-0 data-open:fade-in-0 bg-black/10 duration-100 supports-backdrop-filter:backdrop-blur-xs fixed inset-0 isolate z-50",
});

export const DialogOverlay = (
  props: WithClassName<React.ComponentProps<typeof DialogBackdropPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <DialogBackdropPrimitive
      className={cn(dialogOverlayVariants(), className)}
      {...rest}
    />
  );
};

export const dialogContentVariants = tv({
  // The content is the element in the top layer: centered by its own margins,
  // since there's no positioner around it.
  base: [
    "bg-popover text-popover-foreground data-open:animate-in data-closed:animate-out data-closed:fade-out-0 data-open:fade-in-0 data-closed:zoom-out-95 data-open:zoom-in-95 ring-foreground/10 grid max-w-[calc(100%-2rem)] gap-4 rounded-xl p-4 text-sm ring-1 duration-100 sm:max-w-sm fixed inset-0 z-50 m-auto h-fit max-h-[calc(100dvh-2rem)] w-full overflow-y-auto outline-none",
  ],
  defaultVariants: {
    size: "md",
  },
  variants: {
    bottomStickOnMobile: {
      true: [
        "max-sm:mb-0 max-sm:max-h-[calc(100dvh-3rem)]",
        "max-sm:max-w-none",
        "max-sm:rounded-none max-sm:rounded-t-2xl max-sm:border-x-0 max-sm:border-t max-sm:border-b-0",
        "max-sm:opacity-[calc(1-min(var(--dialog-stack),1))]",
        "max-sm:data-closed:slide-out-to-bottom-5 max-sm:data-open:slide-in-from-bottom-5",
        "max-sm:data-closed:zoom-out-100 max-sm:data-open:zoom-in-100",
      ],
    },
    // From `sm:` up, as the skin's own `sm:max-w-sm`, so a size still wins
    // once the skin is inlined into the installed file (and a `sm:max-w-*`
    // in `className` still beats the size).
    size: {
      "2xl": ["sm:max-w-3xl"],
      "3xl": ["sm:max-w-4xl"],
      "4xl": ["sm:max-w-5xl"],
      "5xl": ["sm:max-w-6xl"],
      "6xl": ["sm:max-w-7xl"],
      fullscreen: ["size-full max-h-none max-w-none sm:max-w-none"],
      lg: ["sm:max-w-xl"],
      md: ["sm:max-w-lg"],
      sm: ["sm:max-w-md"],
      xl: ["sm:max-w-2xl"],
    },
  },
});

interface DialogContentProps
  extends WithClassName<React.ComponentProps<typeof DialogContentPrimitive>>,
    VariantProps<typeof dialogContentVariants> {
  /**
   * Stick the dialog to the bottom of the screen on mobile
   *
   * @default true
   */
  bottomStickOnMobile?: boolean;
  /**
   * Show close button at the top right corner
   *
   * @default true
   */
  showCloseButton?: boolean;
}

export const DialogContent = (props: DialogContentProps) => {
  const {
    showCloseButton = true,
    bottomStickOnMobile = true,
    size = "md",
    className,
    children,
    ...rest
  } = props;

  return (
    <>
      <DialogOverlay />
      <DialogContentPrimitive
        className={cn(
          dialogContentVariants({ bottomStickOnMobile, size }),
          className
        )}
        {...rest}
      >
        {children}
        {showCloseButton ? (
          <DialogClose
            render={
              <Button
                className="absolute top-2 end-2 absolute!"
                size="icon-sm"
                variant="ghost"
              />
            }
          >
            <XIcon aria-hidden="true" />
            <span className="sr-only">Close</span>
          </DialogClose>
        ) : null}
      </DialogContentPrimitive>
    </>
  );
};

interface DialogHeaderProps extends React.ComponentProps<"div"> {
  /**
   * The description of the dialog
   */
  description?: string;
  /**
   * The title of the dialog
   */
  title?: string;
}

export const DialogHeader = (props: DialogHeaderProps) => {
  const { className, title, description, children, ...rest } = props;

  return (
    <div
      className={cn("gap-2 flex flex-col", className)}
      data-slot="dialog-header"
      {...rest}
    >
      {title ? <DialogTitle>{title}</DialogTitle> : null}
      {description ? (
        <DialogDescription>{description}</DialogDescription>
      ) : null}
      {!title && typeof children === "string" ? (
        <DialogTitle>{children}</DialogTitle>
      ) : (
        children
      )}
    </div>
  );
};

export const DialogTitle = (
  props: WithClassName<React.ComponentProps<typeof DialogTitlePrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <DialogTitlePrimitive
      className={cn("text-base leading-none font-medium font-heading", className)}
      {...rest}
    />
  );
};

export const DialogDescription = (
  props: WithClassName<React.ComponentProps<typeof DialogDescriptionPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <DialogDescriptionPrimitive
      className={cn("text-muted-foreground *:[a]:hover:text-foreground text-sm *:[a]:underline *:[a]:underline-offset-3", className)}
      {...rest}
    />
  );
};

interface DialogFooterProps extends React.ComponentProps<"div"> {
  /**
   * Show a close button in the footer
   *
   * @default false
   */
  showCloseButton?: boolean;
}

export const DialogFooter = (props: DialogFooterProps) => {
  const { className, showCloseButton = false, children, ...rest } = props;

  return (
    <div
      className={cn(
        "bg-muted/50 -mx-4 -mb-4 rounded-b-xl border-t p-4 flex flex-col-reverse gap-2 sm:flex-row sm:justify-end",
        className
      )}
      data-slot="dialog-footer"
      {...rest}
    >
      {children}
      {showCloseButton ? (
        <DialogClose render={<Button variant="outline" />}>Close</DialogClose>
      ) : null}
    </div>
  );
};
