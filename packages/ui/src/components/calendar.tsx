"use client";

import { pageLocale } from "@ui-sdk/core";
import {
  addDays,
  daysBetween,
  endOfMonth,
  formatDate,
  startOfWeek,
  todayDate,
  toISODate,
  weekdayNames,
} from "@ui-sdk/core/date";
import {
  CalendarDay as CalendarDayPart,
  type CalendarDayState,
  CalendarGrid,
  type CalendarGridState,
  CalendarHeading,
  CalendarMonthSelect,
  CalendarNext,
  CalendarPrevious,
  Calendar as CalendarPrimitive,
  type CalendarSelectState,
  type CalendarValue,
  CalendarWeekday,
  CalendarYearSelect,
  createCalendarController,
} from "@ui-sdk/react/calendar";
import {
  ChevronDownIcon,
  ChevronLeftIcon,
  ChevronRightIcon,
} from "lucide-react";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";
import {
  type ButtonProps,
  buttonVariants,
} from "@hardness/ui/components/button";

/** A range of days, as react-day-picker writes one: `to` is missing while only the start is picked. */
export interface DateRange {
  from: Date | undefined;
  to?: Date | undefined;
}

/** The days before a date, that date excluded. */
export interface DateBefore {
  before: Date;
}

/** The days after a date, that date excluded. */
export interface DateAfter {
  after: Date;
}

/** The days between `after` and `before`, both excluded. */
export interface DateInterval {
  after: Date;
  before: Date;
}

/** Days of the week, 0 for Sunday. */
export interface DayOfWeek {
  dayOfWeek: number | number[];
}

/**
 * Which days a prop like `disabled` or a modifier names: `true` for every day,
 * a date, a list of them, a range, the days before or after a date, weekdays
 * or a function.
 */
export type Matcher =
  | boolean
  | ((date: Date) => boolean)
  | Date
  | Date[]
  | DateRange
  | DateBefore
  | DateAfter
  | DateInterval
  | DayOfWeek;

/** A day's flags: `selected`, `today`, `outside`, `disabled`, `range_start`… and your own modifiers. */
export type Modifiers = Record<string, boolean>;

/** The day a day button shows. */
export interface CalendarDayInfo {
  /** The day, at local midnight. */
  date: Date;
  /** The first day of the month whose grid it's in. */
  displayMonth: Date;
  /** The day as an ISO date, like `"2026-11-16"`. */
  isoDate: string;
  /** Whether it belongs to the month before or after its grid's. */
  outside: boolean;
}

export type DayButtonProps = React.ComponentProps<"span"> & {
  day: CalendarDayInfo;
  modifiers: Modifiers;
};

export interface ChevronProps {
  className?: string;
  disabled?: boolean;
  orientation?: "up" | "down" | "left" | "right";
  size?: number;
}

export interface DropdownOption {
  disabled: boolean;
  label: string;
  value: number;
}

export type DropdownProps = Omit<
  React.ComponentProps<"select">,
  "children" | "onChange" | "value"
> & {
  onChange?: (event: React.ChangeEvent<HTMLSelectElement>) => void;
  options?: DropdownOption[];
  value?: number | string;
};

export type MonthCaptionProps = React.ComponentProps<"div"> & {
  /** The month the caption names, its first day. */
  calendarMonth: { date: Date };
  /** Which of the months shown it is, from 0. */
  displayIndex: number;
};

/** The parts a calendar renders that you can replace. */
export interface CalendarComponents {
  Chevron?: React.ComponentType<ChevronProps>;
  DayButton?: React.ComponentType<DayButtonProps>;
  Dropdown?: React.ComponentType<DropdownProps>;
  DropdownNav?: React.ComponentType<React.ComponentProps<"div">>;
  MonthCaption?: React.ComponentType<MonthCaptionProps>;
}

/** How the calendar writes what it shows. */
export interface CalendarFormatters {
  formatCaption: (month: Date) => string;
  formatDay: (date: Date) => string;
  formatMonthDropdown: (month: Date) => string;
  formatWeekdayName: (weekday: Date) => string;
  formatWeekNumber: (weekNumber: number) => string;
  formatYearDropdown: (year: Date) => string;
}

/** The elements `classNames` styles. A key replaces the calendar's own classes for it. */
export type CalendarClassNames = Partial<
  Record<
    | "root"
    | "months"
    | "month"
    | "month_caption"
    | "caption_label"
    | "nav"
    | "button_previous"
    | "button_next"
    | "dropdowns"
    | "dropdown_root"
    | "dropdown"
    | "month_grid"
    | "weekdays"
    | "weekday"
    | "week"
    | "week_number"
    | "week_number_header"
    | "day"
    | "day_button"
    | "selected"
    | "today"
    | "outside"
    | "disabled"
    | "hidden"
    | "range_start"
    | "range_middle"
    | "range_end"
    | "footer",
    string
  >
>;

/** The event a selection came from: the press or the key, when there was one. */
type SelectEvent = Event | undefined;

interface CalendarBaseProps
  extends Omit<
    React.ComponentProps<"div">,
    "children" | "className" | "defaultValue" | "onSelect"
  > {
  /** The variant of the previous and next month buttons. */
  buttonVariant?: ButtonProps["variant"];
  /** A label naming the month, or selects to jump to a month and year. */
  captionLayout?: "label" | "dropdown" | "dropdown-months" | "dropdown-years";
  className?: string;
  classNames?: CalendarClassNames;
  components?: CalendarComponents;
  /** The month shown first, when uncontrolled. Defaults to today's. */
  defaultMonth?: Date;
  /** Days that can't be picked. They stay focusable, so keyboard users hear them. */
  disabled?: Matcher | Matcher[];
  /** The last month that can be shown. */
  endMonth?: Date;
  /** Shows six weeks in every month, so the calendar keeps its height. */
  fixedWeeks?: boolean;
  /** Content under the months, announced as it changes. */
  footer?: React.ReactNode;
  formatters?: Partial<CalendarFormatters>;
  /** Hides the previous and next month buttons. */
  hideNavigation?: boolean;
  /** Hides the row of weekday names. */
  hideWeekdays?: boolean;
  /** The language of names and labels: a tag like `"de-DE"`, or a locale object with a `code`. */
  locale?: string | { code?: string };
  /** Flags days for `modifiersClassNames`, and for a custom `DayButton`. */
  modifiers?: Record<string, Matcher | Matcher[] | undefined>;
  /** Classes for the days a modifier flags, on the day's cell. */
  modifiersClassNames?: Record<string, string>;
  /** The month shown first. Pass it with `onMonthChange` to control it. */
  month?: Date;
  /** How many months show side by side. */
  numberOfMonths?: number;
  onMonthChange?: (month: Date) => void;
  /** Turns all the months shown at once, rather than one. */
  pagedNavigation?: boolean;
  /** Shows the days of the months before and after at the edges. */
  showOutsideDays?: boolean;
  /** Shows the week number at the start of each week. */
  showWeekNumber?: boolean;
  /** The first month that can be shown. */
  startMonth?: Date;
  /** The time zone that says which day today is. */
  timeZone?: string;
  /** Today's date, marked with `aria-current="date"`. Defaults to today in `timeZone`. */
  today?: Date;
  /** The first day of the week, 0 for Sunday. Defaults to the locale's. */
  weekStartsOn?: 0 | 1 | 2 | 3 | 4 | 5 | 6;
}

interface CalendarNoSelectionProps {
  /** Without a mode, days can be focused but not selected. */
  mode?: undefined;
  onSelect?: undefined;
  required?: undefined;
  selected?: undefined;
}

interface CalendarSingleProps {
  mode: "single";
  onSelect?: (
    selected: Date | undefined,
    triggerDate: Date,
    modifiers: Modifiers,
    event: SelectEvent
  ) => void;
  /** Keeps a date selected: a second press on it doesn't clear it. */
  required?: boolean;
  /** The selected day. Without it, the calendar keeps its own. */
  selected?: Date | undefined;
}

interface CalendarMultipleProps {
  /** The most days that can be selected. */
  max?: number;
  /** The fewest days that can be selected. */
  min?: number;
  mode: "multiple";
  onSelect?: (
    selected: Date[] | undefined,
    triggerDate: Date,
    modifiers: Modifiers,
    event: SelectEvent
  ) => void;
  /** Keeps at least one day selected. */
  required?: boolean;
  selected?: Date[] | undefined;
}

interface CalendarRangeProps {
  /** Keeps disabled days out of a range. */
  excludeDisabled?: boolean;
  /** The most days a range can span, both ends counted. */
  max?: number;
  /** The fewest days a range can span, both ends counted. */
  min?: number;
  mode: "range";
  /** Runs when a range starts, with only `from`, and once its end is picked. */
  onSelect?: (
    selected: DateRange | undefined,
    triggerDate: Date,
    modifiers: Modifiers,
    event: SelectEvent
  ) => void;
  required?: boolean;
  selected?: DateRange | undefined;
}

export type CalendarProps = CalendarBaseProps &
  (
    | CalendarNoSelectionProps
    | CalendarSingleProps
    | CalendarMultipleProps
    | CalendarRangeProps
  );

const pad = (value: number) => String(value).padStart(2, "0");

/** A day as an ISO date, from its local year, month and day. */
const isoOf = (date: Date) => toISODate(date) ?? "";

/** A `Date` at local midnight. `new Date(year, …)` reads 0 to 99 as 19xx. */
const localDate = (year: number, monthIndex: number, day: number) => {
  const date = new Date(2000, 0, 1);
  date.setFullYear(year, monthIndex, day);
  return date;
};

/** An ISO date as a `Date` at local midnight. */
const dateOf = (iso: string) => {
  const [year, month, day] = iso.split("-").map(Number);
  return localDate(year, month - 1, day ?? 1);
};

const monthOfDate = (date: Date) => isoOf(date).slice(0, 7);

type ObjectMatcher = Exclude<
  Matcher,
  boolean | Date | Date[] | ((date: Date) => boolean)
>;

/** `{ before }`, `{ after }`, or both: the days between them, or outside them when reversed. */
const matchesBounds = (
  iso: string,
  matcher: Partial<DateBefore & DateAfter>
) => {
  const before = matcher.before && isoOf(matcher.before);
  const after = matcher.after && isoOf(matcher.after);
  if (before && after) {
    return before > after
      ? iso > after && iso < before
      : iso > after || iso < before;
  }
  return before ? iso < before : iso > (after as string);
};

const matchesObject = (iso: string, matcher: ObjectMatcher) => {
  if ("dayOfWeek" in matcher) {
    return [matcher.dayOfWeek].flat().includes(dateOf(iso).getDay());
  }
  if ("before" in matcher || "after" in matcher) {
    return matchesBounds(iso, matcher);
  }
  const from = matcher.from && isoOf(matcher.from);
  const to = matcher.to && isoOf(matcher.to);
  if (from && to) {
    return iso >= (from < to ? from : to) && iso <= (from < to ? to : from);
  }
  return iso === (from || to);
};

const matchesOne = (iso: string, matcher: Matcher): boolean => {
  if (typeof matcher === "boolean") {
    return matcher;
  }
  if (typeof matcher === "function") {
    return matcher(dateOf(iso));
  }
  if (matcher instanceof Date) {
    return isoOf(matcher) === iso;
  }
  if (Array.isArray(matcher)) {
    return matcher.some((date) => isoOf(date) === iso);
  }
  return matchesObject(iso, matcher);
};

/** Whether a day is one `matchers` name: a matcher, or a list of them. */
const matches = (iso: string, matchers: Matcher | Matcher[] | undefined) => {
  if (matchers === undefined) {
    return false;
  }
  return Array.isArray(matchers)
    ? (matchers as Matcher[]).some((matcher) => matchesOne(iso, matcher))
    : matchesOne(iso, matchers);
};

/** The selection as UI SDK holds it: an ISO date, a sorted list, or `[start, end]`. */
const toValue = (
  mode: string | undefined,
  selected: unknown
): CalendarValue => {
  if (mode === "multiple") {
    return Array.isArray(selected)
      ? (selected as Date[]).map(isoOf).filter(Boolean).sort()
      : [];
  }
  if (mode === "range") {
    const range = selected as DateRange | undefined;
    if (!(range?.from && range.to)) {
      return null;
    }
    return [isoOf(range.from), isoOf(range.to)].sort() as [string, string];
  }
  return selected instanceof Date ? isoOf(selected) : null;
};

const fromValue = (mode: string | undefined, value: CalendarValue) => {
  if (mode === "multiple") {
    return (value as string[]).map(dateOf);
  }
  if (mode === "range") {
    const [from, to] = (value as string[] | null) ?? [];
    return from && to ? { from: dateOf(from), to: dateOf(to) } : undefined;
  }
  return value ? dateOf(value as string) : undefined;
};

/** A week's number: ISO weeks when weeks start on Monday, else the week holding January 1 is the first. */
const weekNumber = (weekStart: string, weekStartsOn: number) => {
  if (weekStartsOn === 1) {
    // ISO: the week of the year its Thursday is in.
    const thursday = addDays(weekStart, 3);
    const jan4 = `${thursday.slice(0, 4)}-01-04`;
    return Math.floor(daysBetween(startOfWeek(jan4, 1), weekStart) / 7) + 1;
  }
  if (addDays(weekStart, 6).slice(0, 4) !== weekStart.slice(0, 4)) {
    return 1;
  }
  const jan1 = `${weekStart.slice(0, 4)}-01-01`;
  return (
    Math.floor(daysBetween(startOfWeek(jan1, weekStartsOn), weekStart) / 7) + 1
  );
};

/** Two letters per weekday, as react-day-picker writes them, unless two would read the same. */
const weekdayLabels = (locale: string) => {
  const names = weekdayNames(locale, "short", 0);
  const initials = names.map((name) => name.slice(0, 2));
  return new Set(initials).size === names.length ? initials : names;
};

/** The locale a calendar formats in: its prop, else the page's once mounted, as UI SDK reads it. */
const useCalendarLocale = (
  locale: CalendarBaseProps["locale"],
  root: React.RefObject<HTMLElement | null>
) => {
  const tag = typeof locale === "string" ? locale : locale?.code;
  const [page, setPage] = React.useState<string>();
  React.useEffect(() => {
    if (!tag && root.current) {
      setPage(pageLocale(root.current));
    }
  }, [tag, root]);
  return tag ?? page;
};

const assignRef = <T,>(ref: React.Ref<T> | undefined, value: T | null) => {
  if (typeof ref === "function") {
    ref(value);
  } else if (ref) {
    ref.current = value;
  }
};

const DefaultChevron = (props: ChevronProps) => {
  const { className, orientation } = props;

  if (orientation === "left" || orientation === "right") {
    const Icon = orientation === "left" ? ChevronLeftIcon : ChevronRightIcon;
    return (
      <Icon
        aria-hidden="true"
        className={cn("size-4 rtl:rotate-180", className)}
      />
    );
  }
  return (
    <ChevronDownIcon aria-hidden="true" className={cn("size-4", className)} />
  );
};

const DefaultMonthCaption = (props: MonthCaptionProps) => {
  const { calendarMonth: _month, displayIndex: _index, ...rest } = props;

  return <div {...rest} />;
};

const DefaultDropdownNav = (props: React.ComponentProps<"div">) => (
  <div {...props} />
);

/** The calendar's day button classes, for a day drawn by hand. */
export const calendarDayButtonClassName = cn(
  buttonVariants({ size: "icon-md", variant: "ghost" }),
  "cn-calendar-day-button relative isolate z-10 flex aspect-square size-auto w-full min-w-(--cell-size) flex-col gap-1 border-0 font-normal leading-none group-focus/day:relative group-focus/day:z-10 group-focus/day:border-ring group-focus/day:ring-[3px] group-focus/day:ring-ring/50 data-[range-end=true]:rounded-(--cell-radius) data-[range-middle=true]:rounded-none data-[range-start=true]:rounded-(--cell-radius) data-[range-start=true]:rounded-s-(--cell-radius) data-[range-end=true]:rounded-e-(--cell-radius) data-[range-end=true]:bg-primary data-[range-middle=true]:bg-muted data-[range-start=true]:bg-primary data-[selected-single=true]:bg-primary data-[range-end=true]:text-primary-foreground data-[range-middle=true]:text-foreground data-[range-start=true]:text-primary-foreground data-[selected-single=true]:text-primary-foreground dark:hover:text-foreground [&>span]:text-xs [&>span]:opacity-70"
);

/**
 * A day's face, inside the cell that takes focus and the press. A span, not a
 * button: the cell is the grid's focusable day.
 */
export const CalendarDayButton = (
  props: DayButtonProps & {
    /** The locale `data-day` writes the date in. */
    locale?: string | { code?: string };
  }
) => {
  const { className, day, modifiers, locale, ...rest } = props;

  return (
    <span
      className={cn(calendarDayButtonClassName, className)}
      data-day={day.date.toLocaleDateString(
        typeof locale === "string" ? locale : locale?.code
      )}
      // A day that can't be picked fades, as a disabled button does.
      data-disabled={modifiers.disabled || undefined}
      data-range-end={modifiers.range_end}
      data-range-middle={modifiers.range_middle}
      data-range-start={modifiers.range_start}
      data-selected-single={
        modifiers.selected &&
        !modifiers.range_start &&
        !modifiers.range_end &&
        !modifiers.range_middle
      }
      data-size="icon-md"
      data-slot="calendar-day-button"
      data-variant="ghost"
      {...rest}
    />
  );
};

const withCustom = (
  flags: Modifiers,
  iso: string | undefined,
  custom: CalendarBaseProps["modifiers"]
) => {
  if (iso) {
    for (const [name, matcher] of Object.entries(custom ?? {})) {
      flags[name] = matches(iso, matcher);
    }
  }
  return flags;
};

/** The flags react-day-picker gives a day, from UI SDK's state for it. */
const dayModifiers = (
  state: CalendarDayState,
  custom: CalendarBaseProps["modifiers"]
): Modifiers =>
  withCustom(
    {
      disabled: state.disabled,
      focused: false,
      hidden: false,
      outside: state.outside,
      range_end: state.rangeEnd,
      range_middle: state.inRange && !state.rangeStart && !state.rangeEnd,
      range_start: state.rangeStart,
      selected: state.selected,
      today: state.today,
    },
    state.date,
    custom
  );

/** The day an event landed on, and its flags, read from its cell. */
const modifiersOfEvent = (
  event: SelectEvent,
  custom: CalendarBaseProps["modifiers"]
): [string | undefined, Modifiers] => {
  const target = event?.target;
  const cell =
    target instanceof Element ? target.closest("[data-value]") : null;
  const iso = cell?.getAttribute("data-value") ?? undefined;
  const has = (name: string) => cell?.hasAttribute(`data-${name}`) === true;
  const flags = withCustom(
    {
      disabled: has("disabled"),
      focused: cell !== null && cell === document.activeElement,
      hidden: false,
      outside: has("outside"),
      range_end: has("range-end"),
      range_middle: has("range-middle"),
      range_start: has("range-start"),
      selected: has("selected"),
      today: has("today"),
    },
    iso,
    custom
  );
  return [iso, flags];
};

/** The calendar's own classes for each element, with `classNames` replacing them key by key. */
const calendarClassNames = (options: {
  buttonVariant: ButtonProps["variant"];
  captionLayout: NonNullable<CalendarBaseProps["captionLayout"]>;
  classNames: CalendarClassNames | undefined;
  showWeekNumber: boolean;
}): CalendarClassNames => {
  const { buttonVariant, captionLayout, classNames, showWeekNumber } = options;
  const step = cn(
    buttonVariants({ variant: buttonVariant }),
    "size-(--cell-size) select-none p-0 aria-disabled:opacity-50"
  );

  return {
    button_next: step,
    button_previous: step,
    caption_label: cn(
      "select-none font-medium",
      captionLayout === "label"
        ? "cn-calendar-caption text-sm"
        : "h-6 pe-1 ps-1.5 flex items-center gap-1 rounded-(--cell-radius) text-sm [&>svg]:size-3.5 [&>svg]:text-muted-foreground"
    ),
    day: cn(
      "group/day relative aspect-square h-full w-full select-none rounded-(--cell-radius) p-0 text-center outline-none [&:last-child[data-selected]>*]:rounded-e-(--cell-radius)",
      showWeekNumber
        ? "[&:nth-child(2)[data-selected]>*]:rounded-s-(--cell-radius)"
        : "[&:first-child[data-selected]>*]:rounded-s-(--cell-radius)"
    ),
    disabled: "text-muted-foreground opacity-50",
    dropdown: "absolute inset-0 w-full cursor-default bg-popover opacity-0",
    dropdown_root: "has-focus:border-ring border-input has-focus:ring-ring/50 border has-focus:ring-3 relative rounded-(--cell-radius)",
    dropdowns:
      "flex h-(--cell-size) w-full items-center justify-center gap-1.5 font-medium text-sm",
    hidden: "invisible",
    month: "flex w-full flex-col gap-4",
    month_caption:
      "flex h-(--cell-size) w-full items-center justify-center px-(--cell-size)",
    month_grid: "w-full border-collapse",
    months: "relative flex flex-col gap-4 md:flex-row",
    nav: "absolute inset-x-0 top-0 flex w-full items-center justify-between gap-1",
    outside: "text-muted-foreground aria-selected:text-muted-foreground",
    range_end:
      "relative isolate z-0 rounded-e-(--cell-radius) bg-muted after:absolute after:inset-y-0 after:start-0 after:w-4 after:bg-muted",
    range_middle: "rounded-none",
    range_start:
      "relative isolate z-0 rounded-s-(--cell-radius) bg-muted after:absolute after:inset-y-0 after:end-0 after:w-4 after:bg-muted",
    root: "w-fit",
    today:
      "rounded-(--cell-radius) bg-muted text-foreground data-[selected]:rounded-none",
    week: "mt-2 flex w-full",
    week_number: "select-none text-[0.8rem] text-muted-foreground",
    week_number_header: "w-(--cell-size) select-none",
    weekday:
      "flex-1 select-none rounded-(--cell-radius) font-normal text-[0.8rem] text-muted-foreground",
    weekdays: "flex",
    ...classNames,
  };
};

/**
 * The months the calendar may show, as react-day-picker bounds them: year
 * menus run from a hundred years back to this December unless they're set.
 */
const navigationBounds = (props: CalendarBaseProps) => {
  const { captionLayout, endMonth, startMonth, timeZone, today } = props;
  const todayIso = today ? isoOf(today) : todayDate(timeZone);
  const years =
    captionLayout === "dropdown" || captionLayout === "dropdown-years";
  let firstMonth: string | undefined;
  let lastMonth: string | undefined;
  if (startMonth) {
    firstMonth = monthOfDate(startMonth);
  } else if (years) {
    firstMonth = `${Number(todayIso.slice(0, 4)) - 100}-01`;
  }
  if (endMonth) {
    lastMonth = monthOfDate(endMonth);
  } else if (years) {
    lastMonth = `${todayIso.slice(0, 4)}-12`;
  }
  return {
    firstMonth,
    lastMonth,
    max: lastMonth && endOfMonth(`${lastMonth}-01`),
    min: firstMonth && `${firstMonth}-01`,
    todayIso,
  };
};

const clampMonth = (
  month: string,
  bounds: { firstMonth?: string; lastMonth?: string }
) => {
  if (bounds.lastMonth && month > bounds.lastMonth) {
    return bounds.lastMonth;
  }
  if (bounds.firstMonth && month < bounds.firstMonth) {
    return bounds.firstMonth;
  }
  return month;
};

type SelectionProps = Pick<
  CalendarProps,
  "mode" | "selected" | "onSelect" | "required" | "modifiers"
> & { maxCount?: number; minCount?: number };

/**
 * The selection, always controlled so UI SDK never switches between the two:
 * `selected` when it's passed, else the calendar's own. A range reports its
 * start as react-day-picker does, `{ from }`, and Escape puts back the range
 * there was.
 */
const useSelection = (props: SelectionProps) => {
  const { mode, selected, onSelect, required, modifiers, maxCount, minCount } =
    props;
  const report = onSelect as ((...args: unknown[]) => void) | undefined;
  const [own, setOwn] = React.useState<CalendarValue>(() =>
    toValue(mode, selected)
  );
  const shown = selected === undefined ? own : toValue(mode, selected);
  const key = JSON.stringify(shown);
  // biome-ignore lint/correctness/useExhaustiveDependencies: the value only changes when its dates do.
  const value = React.useMemo(() => shown, [key]);
  const rangeBeforeAnchor = React.useRef<DateRange | undefined>(undefined);

  const refused = (next: CalendarValue) => {
    const count = Array.isArray(next) ? next.length : 0;
    return (
      mode === "multiple" &&
      ((required && count === 0) ||
        (maxCount !== undefined && count > maxCount) ||
        (minCount !== undefined && count < minCount))
    );
  };

  const onValueChange = (
    next: CalendarValue,
    details: { cancel: () => void; event?: Event }
  ) => {
    // `selected` without `onSelect` can't change, as in react-day-picker.
    if (refused(next) || (selected !== undefined && !onSelect)) {
      details.cancel();
      return;
    }
    const [pressed, flags] = modifiersOfEvent(details.event, modifiers);
    const fallback = Array.isArray(next) ? next.at(-1) : next;
    const trigger = pressed ?? fallback;
    setOwn(next);
    report?.(
      fromValue(mode, next),
      trigger ? dateOf(trigger) : new Date(),
      flags,
      details.event
    );
  };

  const onAnchorChange = (
    anchor: string | null,
    details: { reason: string; event?: Event }
  ) => {
    if (mode !== "range") {
      return;
    }
    if (anchor && details.reason === "item-press") {
      rangeBeforeAnchor.current = fromValue(mode, value) as
        | DateRange
        | undefined;
      const [, flags] = modifiersOfEvent(details.event, modifiers);
      report?.(
        { from: dateOf(anchor), to: undefined },
        dateOf(anchor),
        flags,
        details.event
      );
    } else if (!anchor && details.reason === "escape-key") {
      const before = rangeBeforeAnchor.current;
      report?.(before, before?.from ?? new Date(), {}, details.event);
    }
  };

  return { onAnchorChange, onValueChange, value };
};

/** What the parts inside a calendar share. */
interface CalendarScope {
  Chevron: React.ComponentType<ChevronProps>;
  captionLayout: NonNullable<CalendarBaseProps["captionLayout"]>;
  changeMonth: (kind: "month" | "year", value: number) => void;
  cls: CalendarClassNames;
  DayButton: React.ComponentType<DayButtonProps>;
  Dropdown?: React.ComponentType<DropdownProps>;
  DropdownNav: React.ComponentType<React.ComponentProps<"div">>;
  formatters?: Partial<CalendarFormatters>;
  hideWeekdays: boolean;
  localeTag?: string;
  modifiers?: CalendarBaseProps["modifiers"];
  modifiersClassNames?: Record<string, string>;
  numberOfMonths: number;
  showWeekNumber: boolean;
  weekStartsOn?: number;
}

const CalendarScopeContext = React.createContext<CalendarScope | null>(null);

const useScope = () => React.useContext(CalendarScopeContext) as CalendarScope;

/** The grid's state, for the rows inside it. */
const GridStateContext = React.createContext<CalendarGridState | null>(null);

const CalendarWeekdayRow = () => {
  const { cls, formatters, localeTag, showWeekNumber } = useScope();
  const grid = React.useContext(GridStateContext) as CalendarGridState;
  const labels = React.useMemo(
    () => weekdayLabels(localeTag ?? "en-US"),
    [localeTag]
  );

  return (
    <thead>
      <tr className={cls.weekdays}>
        {showWeekNumber ? (
          <th
            aria-label="Week"
            className={cls.week_number_header}
            scope="col"
          />
        ) : null}
        {grid.weekdays.map((weekday, index) => (
          <CalendarWeekday className={cls.weekday} index={index} key={weekday}>
            {formatters?.formatWeekdayName
              ? // 2026-11-01 is a Sunday.
                formatters.formatWeekdayName(
                  dateOf(addDays("2026-11-01", weekday))
                )
              : labels[weekday]}
          </CalendarWeekday>
        ))}
      </tr>
    </thead>
  );
};

const CalendarDayCell = (props: { date: string; displayMonth: string }) => {
  const { date, displayMonth } = props;
  const scope = useScope();
  const { cls, DayButton, formatters, localeTag, modifiers } = scope;
  const custom = Object.entries(scope.modifiersClassNames ?? {});

  return (
    <CalendarDayPart
      className={(state) => {
        const flags = dayModifiers(state, modifiers);
        return cn(
          cls.day,
          flags.selected && cls.selected,
          flags.today && cls.today,
          flags.outside && cls.outside,
          flags.disabled && cls.disabled,
          flags.range_start && cls.range_start,
          flags.range_middle && cls.range_middle,
          flags.range_end && cls.range_end,
          ...custom.map(([name, value]) => (flags[name] ? value : undefined))
        );
      }}
      value={date}
    >
      {(state) => (
        <DayButton
          className={cls.day_button}
          day={{
            date: dateOf(state.date),
            displayMonth: dateOf(`${displayMonth}-01`),
            isoDate: state.date,
            outside: state.outside,
          }}
          modifiers={dayModifiers(state, modifiers)}
          {...(DayButton === CalendarDayButton ? { locale: localeTag } : {})}
        >
          {formatters?.formatDay
            ? formatters.formatDay(dateOf(state.date))
            : state.label}
        </DayButton>
      )}
    </CalendarDayPart>
  );
};

const CalendarWeekRows = () => {
  const { cls, formatters, showWeekNumber, weekStartsOn } = useScope();
  const grid = React.useContext(GridStateContext) as CalendarGridState;

  return (
    <tbody>
      {grid.weeks.map((week) => {
        const first = week[0].date;
        const number = weekNumber(
          first,
          weekStartsOn ?? dateOf(first).getDay()
        );

        return (
          <tr className={cls.week} key={first}>
            {showWeekNumber ? (
              <th
                aria-label={`Week ${number}`}
                className={cls.week_number}
                scope="row"
              >
                <div className="flex size-(--cell-size) items-center justify-center text-center">
                  {formatters?.formatWeekNumber
                    ? formatters.formatWeekNumber(number)
                    : String(number)}
                </div>
              </th>
            ) : null}
            {week.map((cell) =>
              cell.hidden ? (
                <td className={cn(cls.day, cls.hidden)} key={cell.date} />
              ) : (
                <CalendarDayCell
                  date={cell.date}
                  displayMonth={grid.month}
                  key={cell.date}
                />
              )
            )}
          </tr>
        );
      })}
    </tbody>
  );
};

/** A month or year select: native and invisible over a label, as react-day-picker draws it, or your `Dropdown`. */
const CalendarDropdown = (props: { kind: "month" | "year"; year: number }) => {
  const { kind, year } = props;
  const { changeMonth, Chevron, cls, Dropdown, formatters } = useScope();
  const Select = kind === "month" ? CalendarMonthSelect : CalendarYearSelect;
  const labelOf = (option: DropdownOption) => {
    if (kind === "month" && formatters?.formatMonthDropdown) {
      return formatters.formatMonthDropdown(
        localDate(year, option.value - 1, 1)
      );
    }
    if (kind === "year" && formatters?.formatYearDropdown) {
      return formatters.formatYearDropdown(localDate(option.value, 0, 1));
    }
    return option.label;
  };

  return (
    <Select
      render={(selectProps, state: CalendarSelectState) => {
        const options = state.options.map((option) => ({
          ...option,
          label: labelOf(option),
        }));
        if (Dropdown) {
          return (
            <Dropdown
              aria-label={selectProps["aria-label"]}
              className={cls.dropdown}
              disabled={state.disabled}
              onChange={(event) =>
                changeMonth(kind, Number(event.target.value))
              }
              options={options}
              value={state.value}
            />
          );
        }
        return (
          <span
            className={cls.dropdown_root}
            data-disabled={state.disabled || undefined}
          >
            <select {...selectProps} className={cls.dropdown} />
            <span aria-hidden="true" className={cls.caption_label}>
              {options.find((option) => option.value === state.value)?.label}
              <Chevron orientation="down" />
            </span>
          </span>
        );
      }}
    />
  );
};

const CalendarCaption = (props: {
  grid: CalendarGridState;
  offset: number;
}) => {
  const { grid, offset } = props;
  const { captionLayout, cls, DropdownNav, formatters, localeTag } = useScope();
  const { numberOfMonths } = useScope();
  const monthDate = dateOf(`${grid.month}-01`);
  const year = monthDate.getFullYear();

  if (captionLayout !== "label" && offset === 0) {
    return (
      <DropdownNav className={cls.dropdowns}>
        {captionLayout === "dropdown-years" ? (
          <span className={cls.caption_label}>
            {formatDate(`${grid.month}-01`, localeTag ?? "en-US", {
              month: "long",
            })}
          </span>
        ) : (
          <CalendarDropdown kind="month" year={year} />
        )}
        {captionLayout === "dropdown-months" ? (
          <span className={cls.caption_label}>{year}</span>
        ) : (
          <CalendarDropdown kind="year" year={year} />
        )}
      </DropdownNav>
    );
  }
  const label = formatters?.formatCaption
    ? formatters.formatCaption(monthDate)
    : grid.label;
  // One month's caption is the heading the grid is named by; with several,
  // the heading names them all for screen readers, and each caption shows.
  return numberOfMonths === 1 && captionLayout === "label" ? (
    <CalendarHeading className={cls.caption_label}>{label}</CalendarHeading>
  ) : (
    <span aria-hidden="true" className={cls.caption_label}>
      {label}
    </span>
  );
};

const MonthView = (props: {
  MonthCaption: React.ComponentType<MonthCaptionProps>;
  offset: number;
}) => {
  const { MonthCaption, offset } = props;
  const { cls, hideWeekdays } = useScope();

  return (
    <CalendarGrid
      offset={offset}
      render={(gridProps, grid) => (
        <div className={cls.month}>
          <MonthCaption
            calendarMonth={{ date: dateOf(`${grid.month}-01`) }}
            className={cls.month_caption}
            displayIndex={offset}
          >
            <CalendarCaption grid={grid} offset={offset} />
          </MonthCaption>
          <table {...gridProps} className={cls.month_grid} />
        </div>
      )}
    >
      {(grid) => (
        <GridStateContext.Provider value={grid}>
          {hideWeekdays ? null : <CalendarWeekdayRow />}
          <CalendarWeekRows />
        </GridStateContext.Provider>
      )}
    </CalendarGrid>
  );
};

/** The options a selection mode sets on UI SDK's calendar. */
const modeOptions = (options: {
  excludeDisabled?: boolean;
  maxCount?: number;
  minCount?: number;
  mode: CalendarProps["mode"];
  required?: boolean;
}) => {
  const { excludeDisabled, maxCount, minCount, mode, required } = options;
  const range = mode === "range";
  return {
    allowUnavailable: range ? !excludeDisabled : undefined,
    deselectable: mode === "single" && !required,
    maxDays: range ? maxCount : undefined,
    minDays: range ? minCount : undefined,
    mode: mode ?? "single",
    // Without a mode, days can be focused but not picked.
    readOnly: mode === undefined,
  };
};

export const Calendar = (props: CalendarProps) => {
  const {
    mode,
    selected: _selected,
    onSelect: _onSelect,
    required,
    className,
    classNames,
    buttonVariant = "ghost",
    captionLayout = "label",
    components,
    defaultMonth,
    month,
    onMonthChange,
    startMonth: _startMonth,
    endMonth: _endMonth,
    numberOfMonths = 1,
    pagedNavigation,
    disabled,
    fixedWeeks = false,
    showOutsideDays = true,
    showWeekNumber = false,
    hideNavigation = false,
    hideWeekdays = false,
    weekStartsOn,
    locale,
    today,
    timeZone,
    modifiers,
    modifiersClassNames,
    formatters,
    footer,
    ref,
    role,
    ...other
  } = props;
  const {
    min: minCount,
    max: maxCount,
    excludeDisabled,
    ...rest
  } = other as typeof other &
    Partial<Pick<CalendarRangeProps, "min" | "max" | "excludeDisabled">>;
  const rootRef = React.useRef<HTMLDivElement | null>(null);
  const localeTag = useCalendarLocale(locale, rootRef);
  const [controller] = React.useState(() => createCalendarController());
  const bounds = navigationBounds(props);
  const { min, max, todayIso } = bounds;
  const [initialMonth] = React.useState(() =>
    clampMonth(
      defaultMonth ? monthOfDate(defaultMonth) : todayIso.slice(0, 7),
      bounds
    )
  );
  const selection = useSelection({
    ...(props as SelectionProps),
    maxCount,
    minCount,
  });
  const unavailable = React.useMemo(
    () =>
      disabled === undefined || disabled === false
        ? undefined
        : (iso: string) => matches(iso, disabled),
    [disabled]
  );
  const cls = calendarClassNames({
    buttonVariant,
    captionLayout,
    classNames,
    showWeekNumber,
  });
  const Chevron = components?.Chevron ?? DefaultChevron;
  const scope: CalendarScope = {
    Chevron,
    captionLayout,
    changeMonth: (kind, value) => {
      const [year, monthOfYear] = controller.getMonth().split("-");
      const target =
        kind === "month"
          ? `${year}-${pad(value)}`
          : `${String(value).padStart(4, "0")}-${monthOfYear}`;
      controller.setMonth(clampMonth(target, bounds), {
        reason: "select-change",
      });
    },
    cls,
    DayButton: components?.DayButton ?? CalendarDayButton,
    Dropdown: components?.Dropdown,
    DropdownNav: components?.DropdownNav ?? DefaultDropdownNav,
    formatters,
    hideWeekdays,
    localeTag,
    modifiers,
    modifiersClassNames,
    numberOfMonths,
    showWeekNumber,
    weekStartsOn,
  };
  const MonthCaption = components?.MonthCaption ?? DefaultMonthCaption;
  const months = Array.from(
    { length: Math.max(1, Math.floor(numberOfMonths)) },
    (_, offset) => offset
  );
  const named =
    rest["aria-label"] !== undefined || rest["aria-labelledby"] !== undefined;

  return (
    <CalendarScopeContext.Provider value={scope}>
      <CalendarPrimitive
        {...modeOptions({
          excludeDisabled,
          maxCount,
          minCount,
          mode,
          required,
        })}
        className={cn(
          "p-2 [--cell-radius:var(--radius-md)] [--cell-size:--spacing(7)] group/calendar bg-background in-data-[slot=card-content]:bg-transparent in-data-[slot=popover-content]:bg-transparent",
          cls.root,
          className
        )}
        controller={controller}
        defaultMonth={month ? undefined : initialMonth}
        fixedWeeks={fixedWeeks}
        locale={localeTag}
        max={max}
        min={min}
        month={month ? monthOfDate(month) : undefined}
        monthFormat={captionLayout === "label" ? "long" : "short"}
        months={months.length}
        onAnchorChange={selection.onAnchorChange}
        onMonthChange={(next) => onMonthChange?.(dateOf(`${next}-01`))}
        onValueChange={selection.onValueChange}
        pageBy={pagedNavigation ? "page" : "month"}
        ref={(el: HTMLDivElement | null) => {
          rootRef.current = el;
          assignRef(ref, el);
        }}
        // A named calendar is a group, so the name is announced.
        role={role ?? (named ? "group" : undefined)}
        showOutsideDays={showOutsideDays}
        timeZone={timeZone}
        today={today ? isoOf(today) : undefined}
        unavailable={unavailable}
        value={selection.value}
        weekdayFormat="short"
        weekStartsOn={weekStartsOn}
        {...rest}
      >
        <div className={cls.months}>
          {hideNavigation ? null : (
            <div className={cls.nav}>
              <CalendarPrevious
                className={cls.button_previous}
                data-variant={buttonVariant}
              >
                <Chevron orientation="left" />
              </CalendarPrevious>
              <CalendarNext
                className={cls.button_next}
                data-variant={buttonVariant}
              >
                <Chevron orientation="right" />
              </CalendarNext>
            </div>
          )}
          {numberOfMonths === 1 && captionLayout === "label" ? null : (
            <CalendarHeading className="sr-only" />
          )}
          {months.map((offset) => (
            <MonthView
              key={offset}
              MonthCaption={MonthCaption}
              offset={offset}
            />
          ))}
        </div>
        {footer === undefined ? null : (
          <div aria-live="polite" className={cls.footer} role="status">
            {footer}
          </div>
        )}
      </CalendarPrimitive>
    </CalendarScopeContext.Provider>
  );
};
