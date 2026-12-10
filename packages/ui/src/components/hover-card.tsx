"use client";

import {
  HoverCardContent as HoverCardContentPrimitive,
  HoverCard as HoverCardPrimitive,
  HoverCardTrigger as HoverCardTriggerPrimitive,
} from "@ui-sdk/react/hover-card";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";
import { usePopupContainer } from "@hardness/ui/lib/preview-frame";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

type ContentSide = NonNullable<
  React.ComponentProps<typeof HoverCardContentPrimitive>["side"]
>;

/** UI SDK's logical sides are `start` and `end`; the other bases' names map onto them. */
type HoverCardSide = ContentSide | "inline-start" | "inline-end";

const logicalSide = (side: HoverCardSide): ContentSide => {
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

/** The other bases set the delays on the trigger; UI SDK takes them on the root. */
const TimingContext = React.createContext<
  ((timing: Timing) => void) | undefined
>(undefined);

/**
 * Portals its content (to the docs preview, else the body) as the other
 * bases do. A `container` of your own wins; `null` renders in place.
 */
export const HoverCard = (
  props: React.ComponentProps<typeof HoverCardPrimitive>
) => {
  const { delay, closeDelay, container, ...rest } = props;
  const popup = usePopupContainer(container);
  const [trigger, setTrigger] = React.useState<Timing>({});
  const setTiming = React.useCallback(
    (next: Timing) =>
      setTrigger((previous) =>
        previous.delay === next.delay && previous.closeDelay === next.closeDelay
          ? previous
          : next
      ),
    []
  );

  return popup.withSource(
    <TimingContext.Provider value={setTiming}>
      <HoverCardPrimitive
        closeDelay={closeDelay ?? trigger.closeDelay}
        container={popup.container}
        delay={delay ?? trigger.delay}
        {...rest}
      />
    </TimingContext.Provider>
  );
};

type HoverCardTriggerProps = React.ComponentProps<
  typeof HoverCardTriggerPrimitive
> & {
  /** Milliseconds before the card closes once the pointer leaves it and the trigger. */
  closeDelay?: number;
  /** Milliseconds the pointer rests on the trigger before the card opens. */
  delay?: number;
};

export const HoverCardTrigger = (props: HoverCardTriggerProps) => {
  const { delay, closeDelay, ...rest } = props;
  const setTiming = React.useContext(TimingContext);

  React.useEffect(() => {
    setTiming?.({ closeDelay, delay });
  }, [closeDelay, delay, setTiming]);

  return <HoverCardTriggerPrimitive {...rest} />;
};

type HoverCardContentProps = WithClassName<
  Omit<React.ComponentProps<typeof HoverCardContentPrimitive>, "side">
> & {
  side?: HoverCardSide;
};

export const HoverCardContent = (props: HoverCardContentProps) => {
  const {
    className,
    side = "bottom",
    sideOffset = 4,
    align = "center",
    alignOffset = 0,
    ...rest
  } = props;

  return (
    <HoverCardContentPrimitive
      align={align}
      alignOffset={alignOffset}
      className={cn(
        "data-open:animate-in data-closed:animate-out data-closed:fade-out-0 data-open:fade-in-0 data-closed:zoom-out-95 data-open:zoom-in-95 data-[side=bottom]:slide-in-from-top-2 data-[side=left]:slide-in-from-right-2 data-[side=right]:slide-in-from-left-2 data-[side=top]:slide-in-from-bottom-2 ring-foreground/10 bg-popover text-popover-foreground w-64 rounded-lg p-2.5 text-sm shadow-md ring-1 duration-100 data-[side=inline-start]:slide-in-from-end-2 data-[side=inline-end]:slide-in-from-start-2 z-50 max-w-[min(18rem,calc(100vw-2rem))] origin-(--transform-origin) outline-hidden",
        className
      )}
      side={logicalSide(side)}
      sideOffset={sideOffset}
      {...rest}
    />
  );
};
