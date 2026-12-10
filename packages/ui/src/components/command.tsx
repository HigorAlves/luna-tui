"use client";

import { fuzzyScore, matchRanges } from "@ui-sdk/core/text-match";
import {
  CommandEmpty as CommandEmptyPrimitive,
  CommandGroupLabel,
  CommandGroup as CommandGroupPrimitive,
  CommandInput as CommandInputPrimitive,
  CommandItem as CommandItemPrimitive,
  type CommandItemState,
  CommandList as CommandListPrimitive,
  Command as CommandPrimitive,
  CommandSeparator as CommandSeparatorPrimitive,
  CommandShortcut as CommandShortcutPrimitive,
  type ListAnnouncement,
} from "@ui-sdk/react/command";
import { type RenderProp, renderElement } from "@ui-sdk/react/primitive";
import { CheckIcon, SearchIcon } from "lucide-react";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@hardness/ui/components/dialog";
import {
  InputGroupAddon,
  inputGroupVariants,
} from "@hardness/ui/components/input-group";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

type PrimitiveProps = React.ComponentProps<typeof CommandPrimitive>;

/** cmdk's filter: a score for an item's value and keywords against the search, 0 to hide it. */
type CommandFilter = (
  value: string,
  search: string,
  keywords?: string[]
) => number | boolean;

/**
 * UI SDK's own matching for `"fuzzy"`, `"contains"` and `"startsWith"`, over
 * what cmdk matches: the item's value (its `value`, or its text without one)
 * and its keywords, which score a little lower in a fuzzy match.
 */
const matchWith =
  (mode: "fuzzy" | "contains" | "startsWith"): CommandFilter =>
  (value, search, keywords = []) =>
    mode === "fuzzy"
      ? Math.max(
          fuzzyScore(value, search),
          ...keywords.map((keyword) => fuzzyScore(keyword, search) * 0.95)
        )
      : [value, ...keywords].some(
          (text) => matchRanges(text, search, mode).length > 0
        );

/** What UI SDK says by default after typing pauses, in English. */
const describeList = (change: ListAnnouncement) => {
  if (change.type === "removed") {
    return `${change.label} removed`;
  }
  if (change.loading) {
    return "Loading";
  }
  if (!change.count) {
    return "No results";
  }
  return change.count === 1 ? "1 result" : `${change.count} results`;
};

interface CommandShared {
  /** How many `CommandEmpty` parts are in the page, which say there are no results. */
  empties: React.RefObject<number>;
  /** The command's `label`, which names its search field. */
  label?: string;
  /** The search field's `onValueChange`, when the field controls the search. */
  onInputChange: React.RefObject<((search: string) => void) | undefined>;
  query: string;
  setQuery: (query: string) => void;
}

const CommandContext = React.createContext<CommandShared | null>(null);

export type CommandProps = WithClassName<
  Omit<PrimitiveProps, "filter" | "loop">
> & {
  /** Names the search field, for screen readers (cmdk's `label`). */
  label?: string;
  /**
   * How typing narrows the list: `"fuzzy"`, `"contains"`, `"startsWith"`, or
   * cmdk's function of an item's value, the search and its keywords, which
   * returns a score (0 hides the item).
   *
   * @default "fuzzy"
   */
  filter?: "fuzzy" | "contains" | "startsWith" | CommandFilter;
  /**
   * Whether typing filters the items. Turn it off for results you filter
   * yourself, like a server's.
   *
   * @default true
   */
  shouldFilter?: boolean;
  /**
   * Whether the arrow keys wrap from the last item to the first.
   *
   * @default false
   */
  loop?: boolean;
};

export const Command = (props: CommandProps) => {
  const {
    className,
    label,
    filter,
    shouldFilter = true,
    loop = false,
    query: queryProp,
    defaultQuery = "",
    onQueryChange,
    announcement,
    ...rest
  } = props;
  const empties = React.useRef(0);
  // The search is always controlled here, so the field's own `value` can
  // drive it without UI SDK seeing a switch from uncontrolled.
  const [ownQuery, setOwnQuery] = React.useState(defaultQuery);
  const onInputChange = React.useRef<((search: string) => void) | undefined>(
    undefined
  );
  const query = queryProp ?? ownQuery;
  const shared = React.useMemo(
    () => ({ empties, label, onInputChange, query, setQuery: setOwnQuery }),
    [label, query]
  );

  // cmdk scores an item's value and keywords; UI SDK's own filters read its
  // label, so every filter runs as a function of cmdk's arguments.
  let filterOption: PrimitiveProps["filter"];
  if (shouldFilter) {
    const score =
      typeof filter === "function" ? filter : matchWith(filter ?? "fuzzy");
    filterOption = (item, search) => {
      const value = String(item.value ?? "");
      return value ? score(value, search, item.keywords) : 0;
    };
  } else {
    filterOption = false;
  }

  return (
    <CommandContext.Provider value={shared}>
      <CommandPrimitive
        // A `CommandEmpty` is a live region that says there are no results,
        // so UI SDK's own "No results" would say it twice.
        announcement={(change) =>
          change.type === "results" &&
          !(change.loading || change.count) &&
          empties.current > 0
            ? null
            : (announcement ?? describeList)(change)
        }
        className={cn(
          "bg-popover text-popover-foreground rounded-xl! p-1 flex size-full flex-col overflow-hidden",
          className
        )}
        filter={filterOption}
        loop={loop}
        onQueryChange={(next, details) => {
          setOwnQuery(next);
          onQueryChange?.(next, details);
          onInputChange.current?.(next);
        }}
        query={query}
        {...rest}
      />
    </CommandContext.Provider>
  );
};

export const CommandDialog = (
  props: Omit<React.ComponentProps<typeof Dialog>, "children"> & {
    /** The dialog's title, for screen readers. */
    title?: string;
    /** The dialog's description, for screen readers. */
    description?: string;
    className?: string;
    /** Shows the close button in the corner. */
    showCloseButton?: boolean;
    children: React.ReactNode;
  }
) => {
  const {
    title = "Command Palette",
    description = "Search for a command to run...",
    children,
    className,
    showCloseButton = false,
    ...rest
  } = props;

  return (
    <Dialog {...rest}>
      <DialogContent
        bottomStickOnMobile={false}
        // Its top a third of the way down, so it stays put as the list grows
        // and shrinks below; a column, so a short screen shrinks the list.
        className={cn(
          "rounded-xl! top-1/3 bottom-auto my-0 flex max-h-[calc(200dvh/3-1rem)] flex-col overflow-hidden p-0",
          className
        )}
        showCloseButton={showCloseButton}
        size="lg"
      >
        <DialogHeader className="sr-only">
          <DialogTitle>{title}</DialogTitle>
          <DialogDescription>{description}</DialogDescription>
        </DialogHeader>
        {children}
      </DialogContent>
    </Dialog>
  );
};

type CommandInputProps = WithClassName<
  Omit<
    React.ComponentProps<typeof CommandInputPrimitive>,
    "value" | "defaultValue"
  >
> & {
  /** The search, to control it from the field (cmdk's API). */
  value?: string;
  /** Runs as the search changes. */
  onValueChange?: (search: string) => void;
};

export const CommandInput = (props: CommandInputProps) => {
  const { className, placeholder, value, onValueChange, ref, ...rest } = props;
  const shared = React.useContext(CommandContext);
  const input = React.useRef<HTMLInputElement | null>(null);
  const setRef = React.useCallback(
    (el: HTMLInputElement | null) => {
      input.current = el;
      if (typeof ref === "function") {
        ref(el);
      } else if (ref) {
        ref.current = el;
      }
    },
    [ref]
  );

  React.useLayoutEffect(() => {
    if (!shared) {
      return;
    }
    shared.onInputChange.current = onValueChange;
    if (value !== undefined && value !== shared.query) {
      shared.setQuery(value);
    }
  });

  return (
    <div
      className="p-1 pb-0 w-full"
      data-slot="command-input-wrapper"
    >
      {/* A plain group: UI SDK's InputGroup holds an Input, not a command's. */}
      {/* biome-ignore lint/a11y/useSemanticElements: a <fieldset> would add form semantics and its own border and padding around a single input. */}
      <div
        className={cn(inputGroupVariants(), "bg-input/30 border-input/30 h-8! rounded-lg! shadow-none! *:data-[slot=input-group-addon]:ps-2! w-full")}
        data-slot="input-group"
        role="group"
      >
        <CommandInputPrimitive
          aria-label={
            rest["aria-label"] ?? shared?.label ?? placeholder ?? "Search"
          }
          className={cn(
            "w-full text-sm outline-hidden disabled:cursor-not-allowed disabled:opacity-50",
            className
          )}
          placeholder={placeholder}
          ref={setRef}
          {...rest}
        />
        <InputGroupAddon
          onMouseDown={(event) => {
            // As the other bases' addon: a press on the icon goes to the field.
            event.preventDefault();
            input.current?.focus();
          }}
        >
          <SearchIcon aria-hidden="true" className="size-4 shrink-0 opacity-50" />
        </InputGroupAddon>
      </div>
    </div>
  );
};

export const CommandList = (
  props: WithClassName<React.ComponentProps<typeof CommandListPrimitive>>
) => {
  const { className, children, ...rest } = props;
  // cmdk's markup puts the empty message in the list; UI SDK's list is a
  // listbox, which holds only options, so the message renders after it.
  const empty: React.ReactNode[] = [];
  const items: React.ReactNode[] = [];
  for (const child of React.Children.toArray(children)) {
    if (React.isValidElement(child) && child.type === CommandEmpty) {
      empty.push(child);
    } else {
      items.push(child);
    }
  }

  return (
    <>
      <CommandListPrimitive
        className={cn(
          "no-scrollbar max-h-72 scroll-py-1 outline-none overflow-y-auto overflow-x-hidden",
          className
        )}
        {...rest}
      >
        {items}
      </CommandListPrimitive>
      {empty}
    </>
  );
};

export const CommandEmpty = (
  props: WithClassName<React.ComponentProps<typeof CommandEmptyPrimitive>>
) => {
  const { className, ...rest } = props;
  const shared = React.useContext(CommandContext);

  React.useLayoutEffect(() => {
    if (!shared) {
      return;
    }
    const { empties } = shared;
    empties.current += 1;
    return () => {
      empties.current -= 1;
    };
  }, [shared]);

  return (
    // UI SDK keeps it in the page as a live region; it takes no room while
    // there's nothing to say.
    <CommandEmptyPrimitive
      className={cn("py-6 text-center text-sm empty:py-0", className)}
      {...rest}
    />
  );
};

export const CommandGroup = (
  props: WithClassName<React.ComponentProps<typeof CommandGroupPrimitive>> & {
    /** The group's heading, which names it. */
    heading?: React.ReactNode;
  }
) => {
  const { className, heading, children, ...rest } = props;

  return (
    <CommandGroupPrimitive
      className={cn("text-foreground **:[[cmdk-group-heading]]:text-muted-foreground overflow-hidden p-1 **:[[cmdk-group-heading]]:px-2 **:[[cmdk-group-heading]]:py-1.5 **:[[cmdk-group-heading]]:text-xs **:[[cmdk-group-heading]]:font-medium", className)}
      {...rest}
    >
      {heading === undefined || heading === null || heading === false ? null : (
        // The skins style the heading by cmdk's attribute.
        <CommandGroupLabel cmdk-group-heading="">{heading}</CommandGroupLabel>
      )}
      {children}
    </CommandGroupPrimitive>
  );
};

export const CommandSeparator = (
  props: WithClassName<React.ComponentProps<typeof CommandSeparatorPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <CommandSeparatorPrimitive
      className={cn("bg-border -mx-1 h-px", className)}
      {...rest}
    />
  );
};

/** The text a search matches in an item's content, without its shortcut. */
const textOf = (node: React.ReactNode): string => {
  if (typeof node === "string" || typeof node === "number") {
    return String(node);
  }
  if (Array.isArray(node)) {
    return node.map(textOf).join(" ");
  }
  if (React.isValidElement(node) && node.type !== CommandShortcut) {
    return textOf((node.props as { children?: React.ReactNode }).children);
  }
  return "";
};

// The skins mark the highlighted item by cmdk's `data-selected`.
const selectedWhileHighlighted =
  (render?: RenderProp<CommandItemState>): RenderProp<CommandItemState> =>
  (props, state) =>
    renderElement(
      "div",
      { ...props, "data-selected": state.highlighted ? "true" : undefined },
      render,
      state
    );

type CommandItemProps = WithClassName<
  Omit<React.ComponentProps<typeof CommandItemPrimitive>, "onSelect">
> & {
  /**
   * Runs when the item runs, by a press or Enter, with its value: `value`, or
   * its text without one. A Promise marks it pending until it settles.
   */
  onSelect?: (value: string) => unknown;
};

export const CommandItem = (props: CommandItemProps) => {
  const {
    className,
    children,
    value,
    label,
    keywords,
    onSelect,
    render,
    ...rest
  } = props;
  // cmdk's value: the `value` given, or the item's text. The search reads
  // it and the keywords, as cmdk's does.
  const text = label ?? textOf(children).replace(/\s+/g, " ").trim();
  const resolved = value ?? (text || undefined);

  return (
    <CommandItemPrimitive
      className={cn(
        "data-selected:bg-muted data-selected:text-foreground data-selected:*:[svg]:text-foreground relative flex cursor-default items-center gap-2 rounded-sm px-2 py-1.5 text-sm outline-hidden select-none in-data-[slot=dialog-content]:rounded-lg! [&_svg:not([class*='size-'])]:size-4 group/command-item data-disabled:pointer-events-none data-disabled:opacity-50 [&_svg]:pointer-events-none [&_svg]:shrink-0",
        className
      )}
      keywords={keywords}
      label={text || undefined}
      onSelect={onSelect ? () => onSelect(resolved ?? "") : undefined}
      render={selectedWhileHighlighted(render)}
      value={resolved}
      {...rest}
    >
      {children}
      <CheckIcon
        aria-hidden="true"
        className="ms-auto opacity-0 group-has-data-[slot=command-shortcut]/command-item:hidden group-data-[checked=true]/command-item:opacity-100"
      />
    </CommandItemPrimitive>
  );
};

/** The keys of an item's shortcut: its text, or, without one, the item's `shortcut` for this platform. */
export const CommandShortcut = (
  props: WithClassName<React.ComponentProps<typeof CommandShortcutPrimitive>>
) => {
  const { className, children, ...rest } = props;

  return children === undefined || children === null ? (
    <CommandShortcutPrimitive
      className={cn("text-muted-foreground group-data-selected/command-item:text-foreground ms-auto text-xs tracking-widest", className)}
      {...rest}
    />
  ) : (
    <span
      className={cn("text-muted-foreground group-data-selected/command-item:text-foreground ms-auto text-xs tracking-widest", className)}
      data-slot="command-shortcut"
      {...(rest as React.ComponentProps<"span">)}
    >
      {children}
    </span>
  );
};
