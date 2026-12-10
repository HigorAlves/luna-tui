"use client";

import { renderElement } from "@ui-sdk/react/primitive";
import {
  TabsList as TabsListPrimitive,
  TabsPanel,
  Tabs as TabsPrimitive,
  TabsTab,
} from "@ui-sdk/react/tabs";
import React from "react";
import { tv, type VariantProps } from "tailwind-variants";
import { cn } from "@hardness/ui/lib/utils";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

type Activation = "automatic" | "manual";

interface ListOptions {
  activation?: Activation;
  loop?: boolean;
}

/** The list's keyboard options, which UI SDK takes on the root. */
const ListOptionsContext = React.createContext<
  ((options: ListOptions) => void) | null
>(null);

const tabsRootClassName = cn(
  "gap-2 group/tabs flex data-horizontal:flex-col"
);

type TabsPrimitiveProps = React.ComponentProps<typeof TabsPrimitive>;

type TabsChangeDetails = Parameters<
  NonNullable<TabsPrimitiveProps["onValueChange"]>
>[1];

/**
 * A method's parameters are checked both ways, so a handler that takes only a
 * string fits as well as an inline one, which reads `string | null`.
 */
type TabsValueChangeHandler = {
  // biome-ignore lint/style/useConsistentMethodSignatures: the method form is what makes the parameter check two-way.
  bivarianceHack(value: string | null, details: TabsChangeDetails): void;
}["bivarianceHack"];

export type TabsProps = WithClassName<
  Omit<TabsPrimitiveProps, "onValueChange">
> & {
  /**
   * Runs when the selection wants to change. `details.reason` says why, and
   * `details.cancel()` stops it. The value is null only when your code
   * selects nothing.
   */
  onValueChange?: TabsValueChangeHandler;
};

export const Tabs = (props: TabsProps) => {
  const {
    className,
    orientation = "horizontal",
    activation,
    loop,
    onValueChange,
    ...rest
  } = props;
  const [list, setList] = React.useState<ListOptions>({});
  const report = React.useCallback((next: ListOptions) => {
    setList((prev) =>
      prev.activation === next.activation && prev.loop === next.loop
        ? prev
        : next
    );
  }, []);

  return (
    <ListOptionsContext.Provider value={report}>
      <TabsPrimitive
        activation={activation ?? list.activation}
        className={cn(tabsRootClassName, className)}
        loop={loop ?? list.loop}
        onValueChange={onValueChange}
        orientation={orientation}
        {...rest}
      />
    </ListOptionsContext.Provider>
  );
};

export const tabsListVariants = tv({
  base: "rounded-lg p-[3px] group-data-horizontal/tabs:h-8 data-[variant=line]:rounded-none group/tabs-list inline-flex w-fit items-center justify-center text-muted-foreground group-data-vertical/tabs:h-fit group-data-vertical/tabs:flex-col",
  defaultVariants: {
    variant: "default",
  },
  variants: {
    variant: {
      default: "cn-tabs-list-variant-default bg-muted",
      line: "cn-tabs-list-variant-line gap-1 bg-transparent",
    },
  },
});

export type TabsListProps = WithClassName<
  React.ComponentProps<typeof TabsListPrimitive>
> &
  VariantProps<typeof tabsListVariants> & {
    /**
     * Select a tab as soon as the arrow keys focus it; otherwise Enter or
     * Space selects it. Sets the tabs' `activation`.
     *
     * @default true
     */
    activateOnFocus?: boolean;
    /** Wrap the arrow keys from the last tab to the first. Sets the tabs' `loop`. */
    loopFocus?: boolean;
  };

export const TabsList = (props: TabsListProps) => {
  const {
    activateOnFocus = true,
    loopFocus,
    className,
    variant = "default",
    ...rest
  } = props;
  const report = React.useContext(ListOptionsContext);

  React.useLayoutEffect(() => {
    report?.({
      activation: activateOnFocus ? undefined : "manual",
      loop: loopFocus,
    });
  }, [activateOnFocus, loopFocus, report]);

  return (
    <TabsListPrimitive
      className={cn(tabsListVariants({ variant }), className)}
      data-variant={variant}
      {...rest}
    />
  );
};

export type TabsTriggerProps = WithClassName<
  React.ComponentProps<typeof TabsTab>
>;

export const TabsTrigger = (props: TabsTriggerProps) => {
  const { className, render, ...rest } = props;

  return (
    <TabsTab
      className={cn(
        "gap-1.5 rounded-md border border-transparent px-1.5 py-0.5 text-sm font-medium group-data-[variant=default]/tabs-list:data-active:shadow-sm group-data-[variant=line]/tabs-list:data-active:shadow-none [&_svg:not([class*='size-'])]:size-4 has-data-[icon=inline-end]:pe-1 has-data-[icon=inline-start]:ps-1 relative inline-flex h-[calc(100%-1px)] flex-1 items-center justify-center whitespace-nowrap text-foreground/70 transition-all hover:text-foreground focus-visible:border-ring focus-visible:outline-1 focus-visible:outline-ring focus-visible:ring-[3px] focus-visible:ring-ring/50 disabled:pointer-events-none disabled:opacity-50 aria-disabled:pointer-events-none aria-disabled:opacity-50 group-data-vertical/tabs:w-full group-data-vertical/tabs:justify-start dark:text-muted-foreground dark:hover:text-foreground [&_svg]:pointer-events-none [&_svg]:shrink-0",
        "group-data-[variant=line]/tabs-list:bg-transparent group-data-[variant=line]/tabs-list:data-active:bg-transparent dark:group-data-[variant=line]/tabs-list:data-active:border-transparent dark:group-data-[variant=line]/tabs-list:data-active:bg-transparent",
        "data-active:bg-background data-active:text-foreground dark:data-active:border-input dark:data-active:bg-input/30 dark:data-active:text-foreground",
        "after:absolute after:bg-foreground after:opacity-0 after:transition-opacity group-data-horizontal/tabs:after:inset-x-0 group-data-vertical/tabs:after:inset-y-0 group-data-vertical/tabs:after:-end-1 group-data-horizontal/tabs:after:bottom-[-5px] group-data-horizontal/tabs:after:h-0.5 group-data-vertical/tabs:after:w-0.5 group-data-[variant=line]/tabs-list:data-active:after:opacity-100",
        className
      )}
      // The skins read the selected tab's `data-active`, as Base UI names it;
      // UI SDK names it `data-selected`.
      render={(tabProps, state) =>
        renderElement(
          "button",
          { ...tabProps, "data-active": state.selected ? "" : undefined },
          render,
          state
        )
      }
      {...rest}
    />
  );
};

export type TabsContentProps = WithClassName<
  React.ComponentProps<typeof TabsPanel>
>;

export const TabsContent = (props: TabsContentProps) => {
  const { className, ...rest } = props;

  return (
    <TabsPanel
      className={cn(
        "text-sm flex-1 outline-none",
        // The panel is a tab stop. Its ring is drawn inside it, where no
        // parent overflow clips it and no content covers it.
        "focus-visible:outline-3 focus-visible:outline-ring/50 focus-visible:outline-solid focus-visible:-outline-offset-3",
        className
      )}
      {...rest}
    />
  );
};
