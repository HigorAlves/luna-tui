"use client";

import { renderElement } from "@ui-sdk/react/primitive";
import {
  TooltipArrow as TooltipArrowPrimitive,
  TooltipContent as TooltipContentPrimitive,
  Tooltip as TooltipPrimitive,
  TooltipTrigger as TooltipTriggerPrimitive,
  type TooltipTriggerState,
} from "@ui-sdk/react/tooltip";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";
import { usePopupContainer } from "@hardness/ui/lib/preview-frame";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

type ContentSide = NonNullable<
  React.ComponentProps<typeof TooltipContentPrimitive>["side"]
>;

/** UI SDK's logical sides are `start` and `end`; the other bases' names map onto them. */
type TooltipSide = ContentSide | "inline-start" | "inline-end";

const logicalSide = (side: TooltipSide): ContentSide => {
  if (side === "inline-start") {
    return "start";
  }
  if (side === "inline-end") {
    return "end";
  }
  return side;
};

interface Timing {
  closeDelay?: number;
  delay?: number;
}

const ProviderContext = React.createContext<Timing>({});

interface TriggerOptions extends Timing {
  closeOnClick?: boolean;
  disabled?: boolean;
}

const sameOptions = (a: TriggerOptions, b: TriggerOptions) =>
  a.closeDelay === b.closeDelay &&
  a.closeOnClick === b.closeOnClick &&
  a.delay === b.delay &&
  a.disabled === b.disabled;

/** The other bases set delays on the trigger and hide the content; UI SDK takes both on the root. */
const TooltipContext = React.createContext<{
  hidden: boolean;
  setHidden: (hidden: boolean) => void;
  setTrigger: (options: TriggerOptions) => void;
} | null>(null);

interface TooltipProviderProps extends Timing {
  children?: React.ReactNode;
  /**
   * Kept for the other bases' markup, and ignored: UI SDK opens a tooltip at
   * once within a fixed 400ms of another closing, Base UI's default here.
   */
  timeout?: number;
}

/**
 * The delays of the tooltips inside, 0 by default. UI SDK needs no provider
 * to group them: once one is open, the next opens at once.
 */
export const TooltipProvider = (props: TooltipProviderProps) => {
  const { delay = 0, closeDelay, children } = props;
  const timing = React.useMemo(
    () => ({ closeDelay, delay }),
    [closeDelay, delay]
  );

  return (
    <ProviderContext.Provider value={timing}>
      {children}
    </ProviderContext.Provider>
  );
};

/**
 * Portals its content (to the docs preview, else the body) as the other
 * bases do. A `container` of your own wins; `null` renders in place.
 */
export const Tooltip = (
  props: React.ComponentProps<typeof TooltipPrimitive>
) => {
  const { delay, closeDelay, closeOnPress, disabled, container, ...rest } =
    props;
  const popup = usePopupContainer(container);
  const provider = React.useContext(ProviderContext);
  const [trigger, setTriggerState] = React.useState<TriggerOptions>({});
  const [hidden, setHidden] = React.useState(false);
  const setTrigger = React.useCallback(
    (next: TriggerOptions) =>
      setTriggerState((previous) =>
        sameOptions(previous, next) ? previous : next
      ),
    []
  );
  const shared = React.useMemo(
    () => ({ hidden, setHidden, setTrigger }),
    [hidden, setTrigger]
  );

  return popup.withSource(
    <TooltipContext.Provider value={shared}>
      <TooltipPrimitive
        closeDelay={closeDelay ?? trigger.closeDelay ?? provider.closeDelay}
        closeOnPress={closeOnPress ?? trigger.closeOnClick}
        container={popup.container}
        delay={delay ?? trigger.delay ?? provider.delay}
        disabled={disabled || trigger.disabled || hidden}
        {...rest}
      />
    </TooltipContext.Provider>
  );
};

type TooltipTriggerProps = React.ComponentProps<
  typeof TooltipTriggerPrimitive
> & {
  /** Milliseconds before closing once the pointer leaves, as the other bases set it here. */
  closeDelay?: number;
  /** Whether pressing the trigger closes the tooltip. */
  closeOnClick?: boolean;
  /** Milliseconds the pointer rests on the trigger before opening. */
  delay?: number;
  /** Stops the tooltip from opening; the trigger itself keeps working. */
  disabled?: boolean;
};

export const TooltipTrigger = (props: TooltipTriggerProps) => {
  const {
    delay,
    closeDelay,
    closeOnClick,
    disabled,
    render,
    "aria-describedby": describedBy,
    ...rest
  } = props;
  const tooltip = React.useContext(TooltipContext);
  const setTrigger = tooltip?.setTrigger;
  const hidden = tooltip?.hidden ?? false;
  const notButton =
    React.isValidElement(render) &&
    typeof render.type === "string" &&
    render.type !== "button";

  React.useEffect(() => {
    setTrigger?.({ closeDelay, closeOnClick, delay, disabled });
  }, [closeDelay, closeOnClick, delay, disabled, setTrigger]);

  // UI SDK's attributes win over ours: its `aria-describedby` replaces the
  // one passed in, keeps pointing at hidden content that isn't rendered, and
  // its `type="button"` lands on a link passed to `render`.
  const rendered = (
    own: Record<string, unknown>,
    state: TooltipTriggerState
  ) => {
    const {
      type,
      "aria-describedby": tip,
      "aria-labelledby": labelledBy,
      ...kept
    } = own;
    const describedByAll = [describedBy, hidden ? undefined : tip]
      .filter(Boolean)
      .join(" ");

    return renderElement(
      "button",
      {
        ...kept,
        "aria-describedby": describedByAll || undefined,
        "aria-labelledby": hidden ? rest["aria-labelledby"] : labelledBy,
        type: notButton ? undefined : type,
      },
      render,
      state
    );
  };

  return <TooltipTriggerPrimitive render={rendered} {...rest} />;
};

type TooltipContentProps = WithClassName<
  Omit<React.ComponentProps<typeof TooltipContentPrimitive>, "side">
> & {
  /** Keeps the tooltip from opening, as the sidebar does while it's expanded. */
  hidden?: boolean;
  side?: TooltipSide;
};

export const TooltipContent = (props: TooltipContentProps) => {
  const {
    className,
    side = "top",
    sideOffset = 4,
    align = "center",
    alignOffset = 0,
    hidden = false,
    children,
    ...rest
  } = props;
  const setHidden = React.useContext(TooltipContext)?.setHidden;

  React.useEffect(() => {
    setHidden?.(hidden);
  }, [hidden, setHidden]);

  // Not rendered while hidden, so it doesn't repeat the trigger's own name.
  if (hidden) {
    return null;
  }

  return (
    <TooltipContentPrimitive
      align={align}
      alignOffset={alignOffset}
      className={cn(
        "data-open:animate-in data-open:fade-in-0 data-open:zoom-in-95 data-[state=delayed-open]:animate-in data-[state=delayed-open]:fade-in-0 data-[state=delayed-open]:zoom-in-95 data-closed:animate-out data-closed:fade-out-0 data-closed:zoom-out-95 data-[side=bottom]:slide-in-from-top-2 data-[side=left]:slide-in-from-right-2 data-[side=right]:slide-in-from-left-2 data-[side=top]:slide-in-from-bottom-2 inline-flex items-center gap-1.5 rounded-md px-3 py-1.5 text-xs has-data-[slot=kbd]:pe-1.5 **:data-[slot=kbd]:relative **:data-[slot=kbd]:isolate **:data-[slot=kbd]:z-50 **:data-[slot=kbd]:rounded-sm data-[side=inline-start]:slide-in-from-end-2 data-[side=inline-end]:slide-in-from-start-2 z-50 w-fit max-w-xs origin-(--transform-origin) bg-foreground text-background",
        className
      )}
      side={logicalSide(side)}
      sideOffset={sideOffset}
      {...rest}
    >
      {children}
      <TooltipArrow />
    </TooltipContentPrimitive>
  );
};

export const TooltipArrow = (
  props: WithClassName<React.ComponentProps<typeof TooltipArrowPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <TooltipArrowPrimitive
      className={cn(
        "size-2.5 translate-y-[calc(-50%-2px)] rotate-45 rounded-[2px] data-[side=inline-end]:top-1/2! data-[side=inline-end]:-start-1 data-[side=inline-end]:-translate-y-1/2 data-[side=inline-start]:top-1/2! data-[side=inline-start]:-end-1 data-[side=inline-start]:-translate-y-1/2 z-50 bg-foreground fill-foreground data-[side=bottom]:top-1 data-[side=left]:top-1/2! data-[side=right]:top-1/2! data-[side=left]:-right-1 data-[side=top]:-bottom-2.5 data-[side=right]:-left-1 data-[side=left]:-translate-y-1/2 data-[side=right]:-translate-y-1/2",
        className
      )}
      {...rest}
    />
  );
};
