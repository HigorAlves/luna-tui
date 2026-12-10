"use client";

import {
  type ListGroup,
  type ListItem,
  type ListSeparator,
  SelectContent as SelectContentPrimitive,
  SelectGroupLabel,
  SelectGroup as SelectGroupPrimitive,
  SelectItemIndicator,
  SelectItem as SelectItemPrimitive,
  SelectItemText,
  Select as SelectPrimitive,
  SelectSeparator as SelectSeparatorPrimitive,
  SelectTrigger as SelectTriggerPrimitive,
  SelectValue as SelectValuePrimitive,
} from "@ui-sdk/react/select";
import { CheckIcon, ChevronDownIcon } from "lucide-react";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";
import { usePopupContainer } from "@hardness/ui/lib/preview-frame";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

type SelectPrimitiveProps<
  T,
  Multiple extends boolean | undefined,
> = React.ComponentProps<typeof SelectPrimitive<T, Multiple>>;

/** UI SDK's `ListItem`, readonly, so `as const` data fits. */
interface SelectListItem<T> {
  readonly disabled?: ListItem<T>["disabled"];
  readonly keywords?: readonly string[];
  readonly label: ListItem<T>["label"];
  readonly value: T;
}

/** UI SDK's `ListGroup`, readonly. */
interface SelectListGroup<T> {
  readonly items: readonly (SelectListItem<T> | (T & string))[];
  readonly label?: ListGroup<T>["label"];
  readonly type: ListGroup<T>["type"];
}

/** The items as data: UI SDK's `ListData`, as a readonly array too. */
export type SelectItems<T = string> = readonly (
  | SelectListItem<T>
  | SelectListGroup<T>
  | Readonly<ListSeparator>
  | (T & string)
)[];

/** `Omit` that keeps a union a union, so the single and `multiple` value props stay apart. */
type DistributiveOmit<T, K extends PropertyKey> = T extends unknown
  ? Omit<T, K>
  : never;

/** The value an entry of `items` stands for: its `value`, a string's own, or its group's items'. */
type EntryValue<Entry> = Entry extends {
  readonly items: readonly (infer Item)[];
}
  ? EntryValue<Item>
  : Entry extends { readonly value: infer Value }
    ? Value
    : Extract<Entry, string>;

/** What a select with no `value` or `defaultValue` holds: a value of `items`, else a string. */
declare const fromItems: unique symbol;
type FromItems = typeof fromItems;

type ValueOf<T, ItemList> = [T] extends [FromItems]
  ? [ItemList] extends [SelectItems<unknown>]
    ? EntryValue<ItemList[number]>
    : string
  : T;

/** What the items' values are checked against: any string for a string value, which may be a narrower union of them. */
type ItemValue<Value> = [Value] extends [string] ? string : Value;

export type SelectProps<
  T = string,
  Multiple extends boolean | undefined = false,
  ItemList extends SelectItems<unknown> | undefined = undefined,
> = DistributiveOmit<
  SelectPrimitiveProps<ValueOf<T, ItemList>, Multiple>,
  "emptyItems" | "items"
> & {
  /**
   * The items as data: strings, `{ value, label }` objects, groups and
   * separators, in a readonly array too. Without `value` or `defaultValue`,
   * they give the value its type.
   */
  items?: ItemList & SelectItems<NoInfer<ItemValue<ValueOf<T, ItemList>>>>;
  /** Items shown instead of `items` while the search field is empty, like recent choices. */
  emptyItems?: SelectItems<NoInfer<ItemValue<ValueOf<T, ItemList>>>>;
};

/**
 * Portals its list (to the docs preview, else the body) as the other bases
 * do. A `container` of your own wins; `null` renders it in place.
 *
 * The value's type is `value`'s or `defaultValue`'s, else a value of `items`,
 * else `string`.
 */
export const Select = <
  T = FromItems,
  Multiple extends boolean | undefined = false,
  ItemList extends SelectItems<unknown> | undefined = undefined,
>(
  props: SelectProps<T, Multiple, ItemList>
) => {
  const { container, ...rest } = props;
  const popup = usePopupContainer(container);
  type Value = ValueOf<T, ItemList>;

  return popup.withSource(
    <SelectPrimitive<Value, Multiple>
      container={popup.container}
      // UI SDK only reads the data; its types ask for mutable arrays.
      {...(rest as SelectPrimitiveProps<Value, Multiple>)}
    />
  );
};

export const SelectGroup = (
  props: WithClassName<React.ComponentProps<typeof SelectGroupPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <SelectGroupPrimitive
      className={cn("scroll-my-1 p-1", className)}
      {...rest}
    />
  );
};

export const SelectValue = (
  props: WithClassName<React.ComponentProps<typeof SelectValuePrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <SelectValuePrimitive
      className={cn("flex flex-1 text-start", className)}
      {...rest}
    />
  );
};

export const SelectTrigger = (
  props: WithClassName<React.ComponentProps<typeof SelectTriggerPrimitive>> & {
    size?: "sm" | "default";
  }
) => {
  const { className, size = "default", children, ...rest } = props;

  return (
    <SelectTriggerPrimitive
      className={cn(
        "border-input data-placeholder:text-muted-foreground dark:bg-input/30 dark:hover:bg-input/50 focus-visible:border-ring focus-visible:ring-ring/50 aria-invalid:ring-destructive/20 dark:aria-invalid:ring-destructive/40 aria-invalid:border-destructive dark:aria-invalid:border-destructive/50 gap-1.5 rounded-lg border bg-transparent py-2 pe-2 ps-2.5 text-sm transition-colors select-none focus-visible:ring-3 aria-invalid:ring-3 data-[size=default]:h-8 data-[size=sm]:h-7 data-[size=sm]:rounded-[min(var(--radius-md),10px)] *:data-[slot=select-value]:gap-1.5 [&_svg:not([class*='size-'])]:size-4 flex w-fit items-center justify-between whitespace-nowrap outline-none disabled:cursor-not-allowed disabled:opacity-50 *:data-[slot=select-value]:line-clamp-1 *:data-[slot=select-value]:flex *:data-[slot=select-value]:items-center [&_svg]:pointer-events-none [&_svg]:shrink-0",
        className
      )}
      data-size={size}
      {...rest}
    >
      {children}
      <ChevronDownIcon
        aria-hidden="true"
        className="text-muted-foreground size-4 pointer-events-none"
      />
    </SelectTriggerPrimitive>
  );
};

type SelectContentProps = WithClassName<
  React.ComponentProps<typeof SelectContentPrimitive>
>;

export const SelectContent = (props: SelectContentProps) => {
  const {
    className,
    side = "bottom",
    sideOffset = 4,
    align = "center",
    alignOffset = 0,
    alignItemWithTrigger = true,
    ...rest
  } = props;

  return (
    <SelectContentPrimitive
      align={align}
      alignItemWithTrigger={alignItemWithTrigger}
      alignOffset={alignOffset}
      className={cn("bg-popover text-popover-foreground data-open:animate-in data-closed:animate-out data-closed:fade-out-0 data-open:fade-in-0 data-closed:zoom-out-95 data-open:zoom-in-95 data-[side=bottom]:slide-in-from-top-2 data-[side=left]:slide-in-from-right-2 data-[side=right]:slide-in-from-left-2 data-[side=top]:slide-in-from-bottom-2 ring-foreground/10 min-w-36 rounded-lg shadow-md ring-1 duration-100 data-[side=inline-start]:slide-in-from-end-2 data-[side=inline-end]:slide-in-from-start-2 relative isolate z-50 max-h-(--available-height) w-(--anchor-width) origin-(--transform-origin) overflow-y-auto overflow-x-hidden data-[align-trigger=true]:animate-none", className )}
      data-align-trigger={alignItemWithTrigger}
      side={side}
      sideOffset={sideOffset}
      {...rest}
    />
  );
};

/**
 * Kept for Base UI's markup, and renders nothing: a UI SDK select's list
 * scrolls natively (wheel, touch, keyboard), with no hover arrows.
 */
export const SelectScrollUpButton = (_props: React.ComponentProps<"div">) =>
  null;

/**
 * Kept for Base UI's markup, and renders nothing: a UI SDK select's list
 * scrolls natively (wheel, touch, keyboard), with no hover arrows.
 */
export const SelectScrollDownButton = (_props: React.ComponentProps<"div">) =>
  null;

/** A group's heading (shadcn/ui's name; UI SDK calls it `SelectGroupLabel`). */
export const SelectLabel = (
  props: WithClassName<React.ComponentProps<typeof SelectGroupLabel>>
) => {
  const { className, ...rest } = props;

  return (
    <SelectGroupLabel className={cn("text-muted-foreground px-1.5 py-1 text-xs", className)} {...rest} />
  );
};

type SelectItemProps<T> = WithClassName<
  React.ComponentProps<typeof SelectItemPrimitive<T>>
>;

export const SelectItem = <T = string>(props: SelectItemProps<T>) => {
  const { className, children, ...rest } = props;

  return (
    <SelectItemPrimitive<T>
      className={cn(
        "focus:bg-accent focus:text-accent-foreground hover:bg-accent hover:text-accent-foreground data-highlighted:bg-accent data-highlighted:text-accent-foreground not-data-[variant=destructive]:focus:**:text-accent-foreground not-data-[variant=destructive]:hover:**:text-accent-foreground not-data-[variant=destructive]:data-highlighted:**:text-accent-foreground gap-1.5 rounded-md py-1 pe-8 ps-1.5 text-sm [&_svg:not([class*='size-'])]:size-4 *:[span]:last:flex *:[span]:last:items-center *:[span]:last:gap-2 relative flex w-full cursor-default select-none items-center outline-hidden data-disabled:pointer-events-none data-disabled:opacity-50 [&_svg]:pointer-events-none [&_svg]:shrink-0",
        className
      )}
      {...rest}
    >
      <SelectItemText className="flex flex-1 gap-2 shrink-0 whitespace-nowrap">
        {children}
      </SelectItemText>
      <SelectItemIndicator className="pointer-events-none absolute end-2 flex size-4 items-center justify-center">
        <CheckIcon
          aria-hidden="true"
          className="pointer-events-none"
        />
      </SelectItemIndicator>
    </SelectItemPrimitive>
  );
};

export const SelectSeparator = (
  props: WithClassName<React.ComponentProps<typeof SelectSeparatorPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <SelectSeparatorPrimitive
      className={cn("bg-border -mx-1 my-1 h-px pointer-events-none", className)}
      {...rest}
    />
  );
};
