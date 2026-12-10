"use client";

import { pageLocale } from "@ui-sdk/core";
import {
  addDays,
  addMonths,
  addYears,
  daysBetween,
  daysInMonth,
  firstDayOfWeek,
  formatDate,
  isISODate,
  monthGrid,
  monthNames,
  todayDate,
  toISODate,
  weekdayNames,
  startOfWeek as weekStartOf,
} from "@ui-sdk/core/date";
import {
  type CalendarDayState,
  type CalendarGridState,
  Calendar as CalendarPrimitive,
  type CalendarValue,
  createCalendarController,
} from "@ui-sdk/react/calendar";
import {
  CalendarDay,
  CalendarGrid,
  CalendarHeading,
  CalendarMonthSelect,
  CalendarNext,
  CalendarPrevious,
  CalendarWeekday,
  CalendarYearSelect,
  createDatePickerController,
  DatePickerClear,
  DatePickerContent as DatePickerContentPrimitive,
  type DatePickerController,
  DatePickerInput as DatePickerInputPrimitive,
  DatePickerPreset,
  DatePicker as DatePickerPrimitive,
  type DatePickerValue as DatePickerPrimitiveValue,
  DatePickerTrigger as DatePickerTriggerPrimitive,
} from "@ui-sdk/react/date-picker";
import { useFieldControl } from "@ui-sdk/react/field";
import { Popover, PopoverContent, PopoverTrigger } from "@ui-sdk/react/popover";
import { renderElement } from "@ui-sdk/react/primitive";
import {
  CalendarIcon,
  ChevronDownIcon,
  ChevronLeftIcon,
  ChevronRightIcon,
  ClockIcon,
} from "lucide-react";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";
import { usePopupContainer } from "@hardness/ui/lib/preview-frame";
import { Button, buttonVariants } from "@hardness/ui/components/button";
import { inputClassName } from "@hardness/ui/components/input";
import {
  InputGroup,
  InputGroupAddon,
  InputGroupInput,
  inputGroupButtonVariants,
  inputGroupVariants,
} from "@hardness/ui/components/input-group";

export {
  createDatePickerController,
  type DatePickerController,
} from "@ui-sdk/react/date-picker";

/** How far `add` and `subtract` move a date. */
export interface DateDuration {
  days?: number;
  months?: number;
  weeks?: number;
  years?: number;
}

/**
 * A calendar day with no time or time zone, as Ark's date picker hands them
 * out: its `year`, `month` (1 to 12) and `day`, with date arithmetic.
 */
export interface DateValue {
  add: (duration: DateDuration) => DateValue;
  /** Days from `other` to this date: negative when this one is earlier. */
  compare: (other: { day: number; month: number; year: number }) => number;
  readonly day: number;
  readonly month: number;
  set: (fields: { day?: number; month?: number; year?: number }) => DateValue;
  subtract: (duration: DateDuration) => DateValue;
  /** This day at midnight, local time. */
  toDate: (timeZone?: string) => Date;
  /** The ISO date, like `"2026-11-16"`. */
  toString: () => string;
  readonly year: number;
}

const pad = (value: number, length = 2) => String(value).padStart(length, "0");

const noSubscription = () => () => undefined;

/**
 * Today, read in the browser only. A server render or a prerender gets null,
 * so the clock isn't read there (Next's Cache Components refuse a page that
 * reads it while prerendering, outside a Suspense boundary).
 */
const useToday = (timeZone?: string): string | null =>
  React.useSyncExternalStore(
    noSubscription,
    () => todayDate(timeZone),
    () => null
  );

/** False on the server and while hydrating, true once mounted. */
const useMounted = (): boolean =>
  React.useSyncExternalStore(
    noSubscription,
    () => true,
    () => false
  );

const isoOfParts = (year: number, month: number, day: number) =>
  `${pad(year, 4)}-${pad(month)}-${pad(day)}`;

class PlainDate implements DateValue {
  readonly year: number;
  readonly month: number;
  readonly day: number;

  constructor(iso: string) {
    const [year, month, day] = iso.split("-").map(Number);
    this.year = year;
    this.month = month;
    this.day = day;
  }

  add(duration: DateDuration) {
    let iso = this.toString();
    iso = addYears(iso, duration.years ?? 0);
    iso = addMonths(iso, duration.months ?? 0);
    iso = addDays(iso, (duration.weeks ?? 0) * 7 + (duration.days ?? 0));
    return new PlainDate(iso);
  }

  subtract(duration: DateDuration) {
    return this.add({
      days: -(duration.days ?? 0),
      months: -(duration.months ?? 0),
      weeks: -(duration.weeks ?? 0),
      years: -(duration.years ?? 0),
    });
  }

  set(fields: { day?: number; month?: number; year?: number }) {
    const year = fields.year ?? this.year;
    const month = Math.min(12, Math.max(1, fields.month ?? this.month));
    const day = Math.min(
      daysInMonth(year, month),
      Math.max(1, fields.day ?? this.day)
    );
    return new PlainDate(isoOfParts(year, month, day));
  }

  compare(other: { day: number; month: number; year: number }) {
    return daysBetween(
      isoOfParts(other.year, other.month, other.day),
      this.toString()
    );
  }

  toDate() {
    // Not `new Date(year, …)`, which reads 0 to 99 as 19xx.
    const date = new Date(2000, 0, 1);
    date.setFullYear(this.year, this.month - 1, this.day);
    return date;
  }

  toString() {
    return isoOfParts(this.year, this.month, this.day);
  }
}

/**
 * A `DateValue` from an ISO date (`"2026-11-16"`), a `Date` (its local day),
 * or another date value.
 */
export const parseDate = (
  value: string | Date | { day: number; month: number; year: number }
): DateValue => {
  const iso =
    typeof value === "string"
      ? value.slice(0, 10)
      : toISODate(
          value instanceof Date
            ? value
            : { day: value.day, month: value.month, year: value.year }
        );
  if (!(iso && isISODate(iso))) {
    throw new RangeError(`Not a date: ${String(value)}`);
  }
  return new PlainDate(iso);
};

type SelectionMode = "single" | "multiple" | "range";

/** The value as UI SDK's date picker holds it, for the single and range modes. */
const toPrimitiveValue = (
  mode: SelectionMode,
  value: DateValue[]
): DatePickerPrimitiveValue => {
  const dates = value.map(String).sort();
  if (mode === "range") {
    return dates.length >= 2 ? [dates[0], dates.at(-1) as string] : null;
  }
  return dates[0] ?? null;
};

const fromPrimitiveValue = (value: CalendarValue): DateValue[] => {
  if (value === null) {
    return [];
  }
  return (Array.isArray(value) ? value : [value]).map(parseDate);
};

/** A date as the trigger and the input show it, like 11/16/2026. */
const formatValue = (iso: string, locale: string) =>
  formatDate(iso, locale, {
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
  });

/** The ISO week a row of days belongs to, read from its fourth day. */
const isoWeek = (week: string[]) => {
  const thursday = addDays(weekStartOf(week[3] ?? week[0], 1), 3);
  const jan4 = `${thursday.slice(0, 4)}-01-04`;
  return Math.floor(daysBetween(weekStartOf(jan4, 1), thursday) / 7) + 1;
};

type Placement =
  `${"top" | "bottom" | "left" | "right"}${"" | "-start" | "-end"}`;

/** Ark's positioning options this date picker reads. */
export interface DatePickerPositioning {
  gutter?: number;
  offset?: { crossAxis?: number; mainAxis?: number };
  placement?: Placement;
}

type DatePickerView = "day" | "month" | "year";

interface DatePickerShared {
  clearValue: () => void;
  closeOnSelect: boolean;
  focusedValue: DateValue;
  getMonths: (options?: {
    format?: "short" | "long";
  }) => { label: string; value: number }[];
  getWeekNumber: (week: DateValue[]) => number;
  getYears: () => { label: string; value: number }[];
  goToNext: () => void;
  goToPrev: () => void;
  ids: { content?: string; input?: string; label?: string; trigger?: string };
  inputId: string;
  invalid: boolean;
  locale: string;
  /** The latest date that can be picked. */
  max?: DateValue;
  /** The earliest date that can be picked. */
  min?: DateValue;
  months: number;
  open: boolean;
  placeholder?: string;
  popup: {
    align: "start" | "center" | "end";
    alignOffset: number;
    keepMounted: boolean;
    side: "top" | "bottom" | "left" | "right";
    sideOffset: number;
  };
  selectionMode: SelectionMode;
  selectToday: () => void;
  setFocusedValue: (date: DateValue) => void;
  setOpen: (open: boolean) => void;
  setValue: (value: DateValue[]) => void;
  setView: (view: DatePickerView) => void;
  showWeekNumbers: boolean;
  /** Today, as an ISO date. */
  /** Null until the page runs in the browser. */
  today: string | null;
  value: DateValue[];
  valueAsString: string[];
  valueId: string;
  view: DatePickerView;
  /** Set when a view change should move focus into the view that shows, as Ark's does. */
  viewFocus: React.RefObject<boolean>;
  visibleRange: { end: DateValue; start: DateValue };
  weekDays: { long: string; narrow: string; short: string }[];
  weeks: DateValue[][];
}

const DatePickerContext = React.createContext<DatePickerShared | null>(null);

/** The grid a table shows, from UI SDK's state for it. */
const GridContext = React.createContext<CalendarGridState | null>(null);

/** The view the nearest `DatePickerView` shows. */
const ViewContext = React.createContext<DatePickerView>("day");

const useShared = (part: string) => {
  const shared = React.useContext(DatePickerContext);
  if (!shared) {
    throw new Error(`${part} must be used inside <DatePicker>.`);
  }
  return shared;
};

/**
 * The date picker's state and actions: its value, the weeks of the month it
 * shows (of the table it's in, inside one), and setters.
 */
export const useDatePicker = () => {
  const shared = useShared("useDatePicker");
  const grid = React.useContext(GridContext);
  return grid
    ? {
        ...shared,
        weeks: grid.weeks.map((week) =>
          week.map((cell) => parseDate(cell.date))
        ),
      }
    : shared;
};

const calendarRootClassName = cn(
  "p-2 [--cell-radius:var(--radius-md)] [--cell-size:--spacing(7)] group/calendar bg-background in-data-[slot=card-content]:bg-transparent in-data-[slot=popover-content]:bg-transparent",
  "w-fit"
);

const assignRef = <T,>(ref: React.Ref<T> | undefined, value: T | null) => {
  if (typeof ref === "function") {
    ref(value);
  } else if (ref) {
    ref.current = value;
  }
};

export interface DatePickerProps
  extends Omit<
    React.ComponentProps<"div">,
    "defaultValue" | "onChange" | "placeholder"
  > {
  /** Closes the calendar once a date, a range's end, or a preset is picked. */
  closeOnSelect?: boolean;
  /** Turns the calendar to this date's month when it opens first. */
  defaultFocusedValue?: DateValue;
  defaultOpen?: boolean;
  defaultValue?: DateValue[];
  disabled?: boolean;
  /** Shows six weeks in every month. */
  fixedWeeks?: boolean;
  /** Turns the calendar to this date's month. */
  focusedValue?: DateValue;
  /** Ids for the parts: `trigger`, `input`, `content`, `label`. */
  ids?: DatePickerShared["ids"];
  /** Marks the field invalid, as a form library reports it. */
  invalid?: boolean;
  /** Dates that can't be picked. They stay focusable, so keyboard users hear them. */
  isDateUnavailable?: (date: DateValue, locale: string) => boolean;
  /** Kept for the other bases: the popup always mounts when it opens. */
  lazyMount?: boolean;
  /** The language of names, labels and typed dates. Defaults to the page's. */
  locale?: string;
  max?: DateValue;
  /** The most dates `selectionMode="multiple"` keeps. */
  maxSelectedDates?: number;
  min?: DateValue;
  /** The name the ISO date submits under. */
  name?: string;
  /** How many months show side by side. */
  numOfMonths?: number;
  onFocusChange?: (details: { focusedValue: DateValue }) => void;
  onOpenChange?: (details: { open: boolean }) => void;
  onValueChange?: (details: {
    value: DateValue[];
    valueAsString: string[];
    view: DatePickerView;
  }) => void;
  open?: boolean;
  /** The input's placeholder. */
  placeholder?: string;
  /** Where the calendar opens: Ark's `placement`, `gutter` and `offset`. */
  positioning?: DatePickerPositioning;
  readOnly?: boolean;
  required?: boolean;
  /** One date, several, or a range. */
  selectionMode?: SelectionMode;
  /** Shows the week number at the start of each week. */
  showWeekNumbers?: boolean;
  /** The first day of the week, 0 for Sunday. Defaults to the locale's. */
  startOfWeek?: number;
  /** The time zone that says which day today is. */
  timeZone?: string;
  /** Keeps the popup in the page while closed when `false`. */
  unmountOnExit?: boolean;
  value?: DateValue[];
}

const placementOf = (
  positioning: DatePickerPositioning | undefined
): Omit<DatePickerShared["popup"], "keepMounted"> => {
  const [side, align = "center"] = (positioning?.placement ?? "top").split(
    "-"
  ) as [DatePickerShared["popup"]["side"], "start" | "end" | undefined];
  return {
    align,
    alignOffset: positioning?.offset?.crossAxis ?? 0,
    side,
    sideOffset: positioning?.offset?.mainAxis ?? positioning?.gutter ?? 8,
  };
};

const DatePickerRoot = (
  props: DatePickerProps & { controller?: DatePickerController }
) => {
  const {
    closeOnSelect = true,
    defaultFocusedValue,
    defaultOpen,
    defaultValue,
    disabled,
    fixedWeeks = false,
    focusedValue,
    ids = {},
    invalid = false,
    isDateUnavailable,
    lazyMount: _lazyMount,
    locale,
    max,
    maxSelectedDates,
    min,
    name,
    numOfMonths = 1,
    onFocusChange,
    onOpenChange,
    onValueChange,
    open,
    placeholder,
    positioning = { placement: "top" },
    readOnly,
    required,
    selectionMode = "single",
    showWeekNumbers = false,
    startOfWeek: weekStartsOn,
    timeZone,
    unmountOnExit = true,
    value,
    className,
    children,
    controller: passedController,
    ref,
    ...rest
  } = props;
  const rootRef = React.useRef<HTMLDivElement | null>(null);
  const [page, setPage] = React.useState<string>();
  React.useEffect(() => {
    if (!locale && rootRef.current) {
      setPage(pageLocale(rootRef.current));
    }
  }, [locale]);
  const localeTag = locale || page;
  const shownLocale = localeTag || "en-US";
  const valueId = React.useId();
  const fallbackInputId = React.useId();
  // The popup portals (to the docs preview, else the body) as the other
  // bases' do; a `container` on `DatePickerContent` wins.
  const popup = usePopupContainer();
  const [ownController] = React.useState(() => createDatePickerController());
  const controller = passedController || ownController;
  const multiple = selectionMode === "multiple";
  // UI SDK's date picker picks one date or a range: several are a calendar
  // in a popover, with a controller of its own.
  const [calendarController] = React.useState(() => createCalendarController());

  const today = useToday(timeZone);
  const [own, setOwn] = React.useState<DateValue[]>(defaultValue ?? []);
  const current = value ?? own;
  const valueKey = current.map(String).join(",");
  // biome-ignore lint/correctness/useExhaustiveDependencies: it only changes when its dates do.
  const dates = React.useMemo(() => current, [valueKey]);

  // Without a date to start on, it starts on today's month, read in the
  // browser. A server render has no clock to read, so it starts on a stand-in
  // (min's month, else January 2000) that only the closed popup's markup
  // would show, and the popup's contents render once mounted. UI SDK gets a
  // month either way, so it never reads the clock during a render either.
  const [initialMonth] = React.useState(() => {
    const first = (focusedValue ?? defaultFocusedValue ?? dates[0])?.toString();
    const browserToday =
      typeof window === "undefined" ? null : todayDate(timeZone);
    return (first ?? browserToday)?.slice(0, 7) ?? null;
  });
  const standIn = min ? String(min).slice(0, 7) : "2000-01";
  const [shownMonth, setShownMonth] = React.useState(initialMonth ?? standIn);
  const [ownOpen, setOwnOpen] = React.useState(defaultOpen ?? false);
  const isOpen = open ?? ownOpen;
  const [view, setView] = React.useState<DatePickerView>("day");
  const viewFocus = React.useRef(false);

  const focusedMonth = focusedValue?.toString().slice(0, 7);

  const unavailable = React.useMemo(
    () =>
      isDateUnavailable
        ? (iso: string) => isDateUnavailable(parseDate(iso), shownLocale)
        : undefined,
    [isDateUnavailable, shownLocale]
  );

  // A `value` without `onValueChange` can't change, as in Ark.
  const locked = value !== undefined && !onValueChange;
  const report = (next: DateValue[]) => {
    setOwn(next);
    onValueChange?.({
      value: next,
      valueAsString: next.map((date) => formatValue(String(date), shownLocale)),
      view,
    });
  };

  const changeOpen = (next: boolean) => {
    setOwnOpen(next);
    if (!next) {
      setView("day");
    }
    onOpenChange?.({ open: next });
  };

  const changeMonth = (next: string) => {
    setShownMonth(next);
    onFocusChange?.({ focusedValue: parseDate(`${next}-01`) });
  };

  const setMonth = (next: string) => {
    if (multiple) {
      calendarController.setMonth(next);
    } else {
      controller.setMonth(next);
    }
  };

  const month = focusedMonth ?? shownMonth;
  const firstDay =
    weekStartsOn === undefined ? firstDayOfWeek(shownLocale) : weekStartsOn;
  const shared: DatePickerShared = {
    clearValue: () => report([]),
    closeOnSelect,
    focusedValue: parseDate(`${month}-01`),
    getMonths: (options) =>
      monthNames(shownLocale, options?.format ?? "long").map(
        (label, index) => ({
          label,
          value: index + 1,
        })
      ),
    getWeekNumber: (week) => isoWeek(week.map(String)),
    getYears: () => {
      const year = Number(month.slice(0, 4));
      const from = min ? min.year : year - 10;
      const to = max ? max.year : year + 10;
      return Array.from({ length: to - from + 1 }, (_, index) => ({
        label: String(from + index),
        value: from + index,
      }));
    },
    goToNext: () => setMonth(addMonths(`${month}-01`, 1).slice(0, 7)),
    goToPrev: () => setMonth(addMonths(`${month}-01`, -1).slice(0, 7)),
    ids,
    inputId: ids.input ?? fallbackInputId,
    invalid,
    locale: shownLocale,
    max,
    min,
    months: numOfMonths,
    open: isOpen,
    placeholder,
    popup: { ...placementOf(positioning), keepMounted: !unmountOnExit },
    selectionMode,
    selectToday: () => {
      const now = today ?? todayDate(timeZone);
      const date = parseDate(now);
      report(
        multiple ? [...dates.filter((d) => String(d) !== now), date] : [date]
      );
      setMonth(now.slice(0, 7));
    },
    setFocusedValue: (date) => setMonth(String(date).slice(0, 7)),
    setOpen: changeOpen,
    setValue: report,
    setView: (next) => {
      viewFocus.current = true;
      setView(next);
    },
    showWeekNumbers,
    today,
    value: dates,
    valueAsString: dates.map((date) => formatValue(String(date), shownLocale)),
    valueId,
    view,
    viewFocus,
    visibleRange: {
      end: parseDate(addDays(addMonths(`${month}-01`, numOfMonths), -1)),
      start: parseDate(`${month}-01`),
    },
    weekDays: [0, 1, 2, 3, 4, 5, 6].map((index) => ({
      long: weekdayNames(shownLocale, "long", firstDay)[index],
      narrow: weekdayNames(shownLocale, "narrow", firstDay)[index],
      short: weekdayNames(shownLocale, "short", firstDay)[index],
    })),
    weeks: monthGrid(`${month}-01`, { fixedWeeks, weekStartsOn: firstDay }).map(
      (week) => week.map(parseDate)
    ),
  };

  const rootProps = {
    className: cn(calendarRootClassName, className),
    "data-invalid": invalid || undefined,
    ref: (el: HTMLDivElement | null) => {
      rootRef.current = el;
      assignRef(ref, el);
    },
    ...rest,
  };

  const calendarOptions = {
    disabled,
    fixedWeeks,
    locale: localeTag,
    max: max?.toString(),
    min: min?.toString(),
    months: numOfMonths,
    readOnly,
    showOutsideDays: true,
    timeZone,
    unavailable,
    weekStartsOn,
  };

  if (multiple) {
    return popup.withSource(
      <DatePickerContext.Provider value={shared}>
        <MultipleContext.Provider
          value={{
            calendar: (content: React.ReactNode) => (
              <MultipleCalendar
                controller={calendarController}
                defaultMonth={initialMonth ?? standIn}
                locked={locked}
                maxSelectedDates={maxSelectedDates}
                month={focusedMonth}
                onMonthChange={changeMonth}
                onValue={(next) => {
                  report(next);
                }}
                options={calendarOptions}
                value={dates}
              >
                {content}
              </MultipleCalendar>
            ),
          }}
        >
          <Popover
            container={popup.container}
            onOpenChange={(next) => changeOpen(next)}
            open={isOpen}
          >
            <div data-slot="date-picker" {...rootProps}>
              {children}
            </div>
          </Popover>
        </MultipleContext.Provider>
      </DatePickerContext.Provider>
    );
  }

  return popup.withSource(
    <DatePickerContext.Provider value={shared}>
      <DatePickerPrimitive
        {...calendarOptions}
        closeOnSelect={closeOnSelect}
        container={popup.container}
        controller={controller}
        defaultMonth={focusedMonth ? undefined : (initialMonth ?? standIn)}
        mode={selectionMode}
        month={focusedMonth}
        name={name}
        onMonthChange={changeMonth}
        onOpenChange={(next) => changeOpen(next)}
        onValueChange={(next, details) => {
          if (locked) {
            details.cancel();
            return;
          }
          report(fromPrimitiveValue(next));
        }}
        open={isOpen}
        required={required}
        value={toPrimitiveValue(selectionMode, dates)}
        {...rootProps}
      >
        {children}
      </DatePickerPrimitive>
    </DatePickerContext.Provider>
  );
};

/** The multiple mode's calendar, rendered by `DatePickerContent` inside its popover. */
const MultipleContext = React.createContext<{
  calendar: (content: React.ReactNode) => React.ReactNode;
} | null>(null);

const MultipleCalendar = (props: {
  children: React.ReactNode;
  controller: ReturnType<typeof createCalendarController>;
  defaultMonth: string;
  locked: boolean;
  maxSelectedDates?: number;
  month?: string;
  onMonthChange: (month: string) => void;
  onValue: (value: DateValue[]) => void;
  options: Omit<React.ComponentProps<typeof CalendarPrimitive>, "children">;
  value: DateValue[];
}) => {
  const {
    children,
    controller,
    defaultMonth,
    locked,
    maxSelectedDates,
    month,
    onMonthChange,
    onValue,
    options,
    value,
  } = props;
  const iso = React.useMemo(() => value.map(String).sort(), [value]);

  return (
    <CalendarPrimitive
      {...options}
      className="contents"
      controller={controller}
      defaultMonth={month ? undefined : defaultMonth}
      mode="multiple"
      month={month}
      onMonthChange={onMonthChange}
      onValueChange={(next, details) => {
        const list = next as string[];
        if (
          locked ||
          (maxSelectedDates !== undefined && list.length > maxSelectedDates)
        ) {
          details.cancel();
          return;
        }
        onValue(list.map(parseDate));
      }}
      value={iso}
    >
      {children}
    </CalendarPrimitive>
  );
};

export const DatePicker = (props: DatePickerProps) => (
  <DatePickerRoot {...props} />
);

/**
 * A date picker driven from outside: pass the controller as `value`
 * (`createDatePickerController()`), as Ark's root provider takes its machine.
 */
export const DatePickerRootProvider = (
  props: Omit<DatePickerProps, "value"> & { value: DatePickerController }
) => {
  const { value, ...rest } = props;

  return <DatePickerRoot controller={value} {...rest} />;
};

type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

const useMultiple = () => React.useContext(MultipleContext);

type TriggerProps = WithClassName<
  React.ComponentProps<typeof DatePickerTriggerPrimitive>
>;

/** Opens the calendar. Pass a `Button` to `render` to draw it as one. */
export const DatePickerTrigger = (props: TriggerProps) => {
  const {
    className,
    children,
    "aria-labelledby": ariaLabelledBy,
    id,
    ...rest
  } = props;
  const shared = useShared("DatePickerTrigger");
  const multiple = useMultiple();
  const empty = shared.value.length === 0;
  const ownId = id ?? shared.ids.trigger;
  // In a Field the trigger is the field's control, as the other bases' label
  // it: the FieldLabel's `for` points at it (its own id, or the field's from
  // the server's HTML on), and the field describes it and disables it.
  const field = useFieldControl({ id: ownId });
  const own = {
    "aria-invalid": shared.invalid || undefined,
    className: cn(
      "justify-start",
      "text-left data-placeholder-shown:[&>span]:text-muted-foreground",
      "active:scale-100",
      "[&_svg:not([class*='text-'])]:opacity-64",
      className
    ),
    "data-placeholder-shown": empty || undefined,
    id: ownId,
    ...rest,
  };
  const joined: typeof own & { "aria-labelledby"?: string } = field
    ? {
        ...own,
        ...field.props({
          ...own,
          // A role keeps the field labelling it with `for` rather than as a
          // button that names itself, which UI SDK leaves without one.
          role: "button",
        }),
      }
    : own;
  // A label names the button with the date it shows, as the other bases' do;
  // without one, UI SDK names it "Choose date" and the date.
  const label =
    ariaLabelledBy ?? (field ? joined["aria-labelledby"] : undefined);
  const triggerProps = {
    ...joined,
    "aria-invalid": joined["aria-invalid"] || undefined,
    "aria-labelledby": label ? `${label} ${shared.valueId}` : undefined,
  };

  return (
    <div data-slot="date-picker-control">
      {multiple ? (
        <PopoverTrigger
          {...(triggerProps as React.ComponentProps<typeof PopoverTrigger>)}
        >
          {children}
        </PopoverTrigger>
      ) : (
        <DatePickerTriggerPrimitive {...triggerProps}>
          {children}
        </DatePickerTriggerPrimitive>
      )}
    </div>
  );
};

type DatePickerInputSize = "sm" | "md" | "lg";

// The control's height for each size, on this base's InputGroup.
const inputGroupSizeClassName: Record<DatePickerInputSize, string> = {
  lg: "h-9",
  md: "",
  sm: "h-7",
};

// As the other bases' InputGroupButton draws it: the button's own size stays
// the default, the group's `icon-xs` sizes it.
const inputTriggerClassName = cn(
  buttonVariants({ variant: "ghost" }),
  inputGroupButtonVariants({ size: "icon-xs" })
);

interface DatePickerInputProps
  extends Omit<
    React.ComponentProps<typeof DatePickerInputPrimitive>,
    "size" | "className" | "end"
  > {
  className?: string;
  /** Which end of a range it holds: `0` for the start, `1` for the end. */
  index?: number;
  /**
   * The size of the input.
   *
   * @default "md"
   */
  size?: DatePickerInputSize;
}

/** A text field that reads a typed date in the page's language, with the button that opens the calendar. */
export const DatePickerInput = (props: DatePickerInputProps) => {
  const { size = "md", className, index = 0, id, placeholder, ...rest } = props;
  const shared = useShared("DatePickerInput");
  const multiple = useMultiple();
  const inputClass = cn(inputClassName, "rounded-none border-0 bg-transparent shadow-none ring-0 focus-visible:ring-0 disabled:bg-transparent aria-invalid:ring-0 dark:bg-transparent dark:disabled:bg-transparent flex-1");

  return (
    <div data-slot="date-picker-control">
      {/* A plain group: UI SDK's InputGroup holds an Input, not a date picker's. */}
      {/* biome-ignore lint/a11y/useSemanticElements: a <fieldset> would add form semantics and its own border and padding around a single input. */}
      <div
        className={cn(
          inputGroupVariants(),
          inputGroupSizeClassName[size],
          className
        )}
        data-size={size}
        data-slot="input-group"
        role="group"
      >
        {multiple ? (
          <input
            aria-invalid={shared.invalid || undefined}
            className={inputClass}
            data-slot="input-group-control"
            id={id ?? (index === 0 ? shared.inputId : undefined)}
            placeholder={placeholder ?? shared.placeholder}
            readOnly
            value={shared.valueAsString.join(", ")}
          />
        ) : (
          <DatePickerInputPrimitive
            aria-invalid={shared.invalid || undefined}
            className={inputClass}
            end={index === 1}
            id={id ?? (index === 0 ? shared.inputId : undefined)}
            placeholder={placeholder ?? shared.placeholder}
            // The skins ring the group while its control has focus, by this slot.
            render={<input data-slot="input-group-control" />}
            {...rest}
          />
        )}
        <InputGroupAddon align="inline-end">
          {multiple ? (
            <PopoverTrigger
              className={inputTriggerClassName}
              data-size="icon-xs"
              data-variant="ghost"
            >
              <CalendarIcon aria-hidden className="text-muted-foreground" />
            </PopoverTrigger>
          ) : (
            <DatePickerTriggerPrimitive
              className={inputTriggerClassName}
              data-size="icon-xs"
              data-variant="ghost"
            >
              <CalendarIcon aria-hidden className="text-muted-foreground" />
            </DatePickerTriggerPrimitive>
          )}
        </InputGroupAddon>
      </div>
    </div>
  );
};

export const DatePickerTimer = (
  props: React.ComponentProps<typeof InputGroupInput>
) => {
  const { className, ...rest } = props;

  return (
    <InputGroup>
      <InputGroupAddon>
        <ClockIcon />
      </InputGroupAddon>
      <InputGroupInput
        className={cn(
          "[&::-webkit-calendar-picker-indicator]:hidden [&::-webkit-calendar-picker-indicator]:appearance-none",
          className
        )}
        step="1"
        type="time"
        {...rest}
      />
    </InputGroup>
  );
};

const contentClassName = cn(
  // The other bases portal the popup out of the root's \`--cell-radius\`, so
  // its days are square; this one opens in place and resets it to match.
  "[--cell-radius:0px] [--cell-size:--spacing(8)]",
  "w-fit min-w-72",
  "p-3",
  "bg-popover",
  "text-popover-foreground",
  "rounded-xl border shadow-lg/5",
  "outline-none",
  "origin-(--transform-origin)",
  "data-closed:fade-out-0 data-open:fade-in-0",
  "data-closed:animate-out data-open:animate-in",
  "data-closed:zoom-out-[98%] data-open:zoom-in-[98%]",
  "motion-reduce:animate-none!"
);

type ContentProps = WithClassName<
  React.ComponentProps<typeof DatePickerContentPrimitive>
>;

/** The popup with the calendar. It opens in place, in the top layer. */
export const DatePickerContent = (props: ContentProps) => {
  const { className, children: parts, ...rest } = props;
  const shared = useShared("DatePickerContent");
  const multiple = useMultiple();
  // The calendar inside shows a month only the browser knows (today's, when
  // there's no date yet), so the closed popup's contents render once mounted.
  const children = useMounted() ? parts : null;
  const { popup } = shared;
  const position = {
    align: popup.align,
    alignOffset: popup.alignOffset,
    keepMounted: popup.keepMounted,
    side: popup.side,
    sideOffset: popup.sideOffset,
  };

  if (multiple) {
    return (
      <PopoverContent
        className={cn(contentClassName, className)}
        // Opening focuses the day with the tab stop, as the date picker's does.
        initialFocus={'[data-slot="calendar-day"][tabindex="0"]'}
        {...position}
        {...(rest as React.ComponentProps<typeof PopoverContent>)}
      >
        {multiple.calendar(children)}
      </PopoverContent>
    );
  }

  return (
    <DatePickerContentPrimitive
      className={cn(contentClassName, className)}
      id={shared.ids.content}
      {...position}
      {...rest}
    >
      {children}
    </DatePickerContentPrimitive>
  );
};

/** The date the picker holds, as text, or the placeholder. */
export const DatePickerValue = (
  props: Omit<React.ComponentProps<"span">, "children"> & {
    placeholder?: string;
    /** What goes between two dates. */
    separator?: string;
  }
) => {
  const { className, placeholder, separator = ", ", ...rest } = props;
  const shared = useShared("DatePickerValue");
  const text = shared.valueAsString.join(separator);

  return (
    <span
      className={cn("font-medium text-sm", className)}
      data-placeholder-shown={text ? undefined : ""}
      data-slot="date-picker-value"
      id={shared.valueId}
      {...rest}
    >
      {text || placeholder}
    </span>
  );
};

export const DatePickerPresetTrigger = (
  props: WithClassName<
    Omit<React.ComponentProps<typeof DatePickerPreset>, "value">
  > & {
    /** The dates it picks: one, or a range's two. */
    value: DateValue[];
  }
) => {
  const { value, ...rest } = props;
  const shared = useShared("DatePickerPresetTrigger");

  return (
    <DatePickerPreset
      value={toPrimitiveValue(shared.selectionMode, value)}
      {...rest}
    />
  );
};

export const DatePickerLabel = (props: React.ComponentProps<"label">) => {
  const shared = useShared("DatePickerLabel");

  return (
    // biome-ignore lint/a11y/noLabelWithoutControl: it names the picker's input by its id.
    <label
      className="font-medium text-sm"
      data-slot="calendar-label"
      htmlFor={shared.inputId}
      id={shared.ids.label}
      {...props}
    />
  );
};

export const DatePickerClearTrigger = (
  props: WithClassName<React.ComponentProps<typeof DatePickerClear>>
) => {
  const shared = useShared("DatePickerClearTrigger");
  const multiple = useMultiple();

  return multiple ? (
    <button
      data-slot="calendar-clear-trigger"
      onClick={() => shared.clearValue()}
      type="button"
      {...(props as React.ComponentProps<"button">)}
    />
  ) : (
    <DatePickerClear {...props} />
  );
};

/** The months shown, like "November 2026". */
export const DatePickerViewDate = (
  props: WithClassName<React.ComponentProps<typeof CalendarHeading>>
) => {
  const { className, ...rest } = props;

  return (
    <CalendarHeading
      className={cn(
        "select-none font-medium text-sm",
        className
      )}
      {...rest}
    />
  );
};

export const DatePickerTodayTrigger = (
  props: React.ComponentProps<typeof Button>
) => {
  const { variant = "outline", size = "lg", onClick, ...rest } = props;
  const shared = useShared("DatePickerTodayTrigger");

  return (
    <Button
      data-slot="calendar-today-trigger"
      onClick={(event, details) => {
        shared.selectToday();
        return onClick?.(event, details);
      }}
      size={size}
      variant={variant}
      {...rest}
    >
      Today
    </Button>
  );
};

const selectClassName =
  "h-(--cell-size) w-full min-w-0 appearance-none bg-transparent py-0 ps-1.5 pe-6 font-medium text-sm outline-none";

const selectWrapperClassName =
  "has-focus:border-ring border-input has-focus:ring-ring/50 border has-focus:ring-3 relative inline-flex items-center rounded-(--cell-radius)";

const selectIconClassName =
  "pointer-events-none absolute inset-e-1.5 top-1/2 size-3.5 -translate-y-1/2 select-none text-muted-foreground";

type SelectProps = WithClassName<
  React.ComponentProps<typeof CalendarYearSelect>
>;

export const DatePickerYearSelect = (props: SelectProps) => {
  const { className, ...rest } = props;

  return (
    <div className={cn(selectWrapperClassName, className)}>
      <CalendarYearSelect className={selectClassName} {...rest} />
      <ChevronDownIcon aria-hidden="true" className={selectIconClassName} />
    </div>
  );
};

export const DatePickerMonthSelect = (props: SelectProps) => {
  const { className, ...rest } = props;
  const shared = useShared("DatePickerMonthSelect");
  // Short names, as the other bases' month menus show; the heading keeps long ones.
  const names = monthNames(shared.locale, "short");

  return (
    <div className={cn(selectWrapperClassName, className)}>
      <CalendarMonthSelect className={selectClassName} {...rest}>
        {(state) =>
          state.options.map((option) => (
            <option
              disabled={option.disabled}
              key={option.value}
              value={option.value}
            >
              {names[option.value - 1]}
            </option>
          ))
        }
      </CalendarMonthSelect>
      <ChevronDownIcon aria-hidden="true" className={selectIconClassName} />
    </div>
  );
};

/** Shows its content while the picker is in its view: days, months or years. */
export const DatePickerView = (
  props: React.ComponentProps<"div"> & { view?: DatePickerView }
) => {
  const { view = "day", className, ref, ...rest } = props;
  const shared = useShared("DatePickerView");
  const root = React.useRef<HTMLDivElement | null>(null);
  const active = shared.view === view;
  const { viewFocus } = shared;

  // Changing the view moves focus to the day, month or year with the tab
  // stop in the view that shows, as Ark's date picker does.
  React.useEffect(() => {
    if (!(active && viewFocus.current)) {
      return;
    }
    viewFocus.current = false;
    // UI SDK gives the new grid's cells their tab stop as they bind, which
    // can take a few frames once the view mounts, so look again until then.
    let frame = 0;
    let tries = 0;
    const focusTabStop = () => {
      const cell = root.current?.querySelector<HTMLElement>(
        '[role="grid"] [tabindex="0"]'
      );
      if (cell) {
        cell.focus({ preventScroll: true });
      } else if (tries < 10) {
        tries += 1;
        frame = requestAnimationFrame(focusTabStop);
      }
    };
    frame = requestAnimationFrame(focusTabStop);
    return () => cancelAnimationFrame(frame);
  }, [active, viewFocus]);

  return active ? (
    <ViewContext.Provider value={view}>
      <div
        className={cn("flex flex-col gap-1", className)}
        data-slot="calendar-view"
        ref={(el) => {
          root.current = el;
          assignRef(ref, el);
        }}
        {...rest}
      />
    </ViewContext.Provider>
  ) : null;
};

const nextView: Record<DatePickerView, DatePickerView> = {
  day: "month",
  month: "year",
  year: "year",
};

/** Moves up a view, from days to months to years. */
export const DatePickerViewTrigger = (
  props: React.ComponentProps<"button">
) => {
  const { className, children, onClick, ...rest } = props;
  const shared = useShared("DatePickerViewTrigger");
  const year = Number(shared.focusedValue.year);
  const decade = year - (year % 10);
  let label: React.ReactNode = children;
  if (label === undefined && shared.view === "month") {
    label = String(year);
  } else if (label === undefined && shared.view === "year") {
    label = `${decade} – ${decade + 9}`;
  }

  return (
    <button
      className={cn(
        "h-6 pe-1 ps-1.5 flex select-none items-center gap-1 rounded-(--cell-radius) font-medium text-sm [&>svg]:size-3.5 [&>svg]:text-muted-foreground",
        className
      )}
      data-slot="calendar-view-trigger"
      onClick={(event) => {
        onClick?.(event);
        if (!event.defaultPrevented) {
          shared.setView(nextView[shared.view]);
        }
      }}
      type="button"
      {...rest}
    >
      {label ?? <DatePickerViewDate />}
    </button>
  );
};

export const DatePickerViewControl = (props: React.ComponentProps<"div">) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn(
        "relative",
        "h-auto w-full",
        "flex items-center gap-1.5",
        className
      )}
      data-slot="calendar-view-control"
      {...rest}
    />
  );
};

type StepProps = WithClassName<React.ComponentProps<typeof CalendarPrevious>>;

const stepClassName = buttonVariants({ size: "icon-md", variant: "ghost" });

/**
 * In the month and year views the step buttons turn a year or a decade, as
 * Ark's do, and stop at `min` and `max`; in the day view, a month (UI SDK's).
 */
const PeriodStep = (props: StepProps & { by: 1 | -1 }) => {
  const { by, className, children, render, onClick, ...rest } = props;
  const shared = useShared("DatePickerPrevTrigger");
  const view = React.useContext(ViewContext);
  const { year, month } = shared.focusedValue;
  const years = view === "year" ? 10 : 1;
  const decade = year - (year % 10);
  // The nearest year the step reaches: the edge of the next decade, or the next year.
  let edge = year + by;
  if (view === "year") {
    edge = by < 0 ? decade - 1 : decade + 10;
  }
  const blocked =
    (shared.min && edge < shared.min.year) ||
    (shared.max && edge > shared.max.year);
  const word = view === "year" ? "decade" : "year";

  return renderElement(
    "button",
    {
      "aria-label": `${by < 0 ? "Previous" : "Next"} ${word}`,
      className: cn(stepClassName, by < 0 ? "me-auto" : "ms-auto", className),
      "data-size": "icon-md",
      "data-slot": by < 0 ? "calendar-previous" : "calendar-next",
      "data-variant": "ghost",
      disabled: Boolean(blocked) || undefined,
      onClick: (event: React.MouseEvent<HTMLButtonElement>) => {
        (onClick as React.MouseEventHandler<HTMLButtonElement> | undefined)?.(
          event
        );
        if (event.defaultPrevented) {
          return;
        }
        const target = clampMonth(
          `${pad(year + by * years, 4)}-${pad(month)}`,
          shared
        );
        shared.setFocusedValue(parseDate(`${target}-01`));
      },
      type: "button",
      ...rest,
      children,
    },
    render
  );
};

export const DatePickerPrevTrigger = (props: StepProps) => {
  const { className, children, ...rest } = props;
  const view = React.useContext(ViewContext);
  const icon = children ?? (
    <ChevronLeftIcon aria-hidden className="rtl:rotate-180" />
  );

  if (view !== "day") {
    return (
      <PeriodStep by={-1} className={className} {...rest}>
        {icon}
      </PeriodStep>
    );
  }

  return (
    <CalendarPrevious
      className={cn(stepClassName, "me-auto", className)}
      data-size="icon-md"
      data-variant="ghost"
      {...rest}
    >
      {icon}
    </CalendarPrevious>
  );
};

export const DatePickerNextTrigger = (props: StepProps) => {
  const { className, children, ...rest } = props;
  const view = React.useContext(ViewContext);
  const icon = children ?? (
    <ChevronRightIcon aria-hidden className="rtl:rotate-180" />
  );

  if (view !== "day") {
    return (
      <PeriodStep by={1} className={className} {...rest}>
        {icon}
      </PeriodStep>
    );
  }

  return (
    <CalendarNext
      className={cn(stepClassName, "ms-auto", className)}
      data-size="icon-md"
      data-variant="ghost"
      {...rest}
    >
      {icon}
    </CalendarNext>
  );
};

/** The grid offset a table shows: its own `offset`, else its `DatePickerTableNextMonth`'s `months`. */
const offsetOf = (children: React.ReactNode): number => {
  let offset = 0;
  React.Children.forEach(children, (child) => {
    if (
      React.isValidElement(child) &&
      child.type === DatePickerTableNextMonth
    ) {
      offset = (child.props as { months?: number }).months ?? 1;
    }
  });
  return offset;
};

/** One month's table: the grid of days. `offset` picks which of the months shown. */
export const DatePickerTable = (
  props: WithClassName<React.ComponentProps<"table">> & { offset?: number }
) => {
  const { className, children, offset, ...rest } = props;
  const view = React.useContext(ViewContext);
  const tableClassName = cn(
    "group",
    "w-full min-w-60",
    "border-collapse",
    className
  );

  if (view !== "day") {
    return (
      <PeriodTable className={tableClassName} view={view} {...rest}>
        {children}
      </PeriodTable>
    );
  }

  return (
    <CalendarGrid
      className={tableClassName}
      offset={offset ?? offsetOf(children)}
      {...(rest as Omit<React.ComponentProps<typeof CalendarGrid>, "offset">)}
    >
      {(grid) => (
        <GridContext.Provider value={grid}>{children}</GridContext.Provider>
      )}
    </CalendarGrid>
  );
};

export const DatePickerTableHead = (props: React.ComponentProps<"thead">) => (
  <thead data-slot="calendar-table-head" {...props} />
);

export const DatePickerTableRow = (props: React.ComponentProps<"tr">) => {
  const { className, ...rest } = props;

  return (
    <tr
      className={cn("mt-2 flex w-full", className)}
      data-slot="calendar-table-row"
      {...rest}
    />
  );
};

const headerCellClassName = cn(
  "flex h-(--cell-size) w-full items-center justify-center",
  "select-none rounded-(--cell-radius) font-normal text-[0.8rem] text-muted-foreground"
);

export const DatePickerTableHeader = (props: React.ComponentProps<"th">) => {
  const { className, ...rest } = props;

  return (
    <th
      className={cn(headerCellClassName, className)}
      data-slot="calendar-table-header"
      scope="col"
      {...rest}
    />
  );
};

export const DatePickerTableBody = (props: React.ComponentProps<"tbody">) => (
  <tbody data-slot="calendar-table-body" {...props} />
);

const cellClassName = cn(
  "group/day relative",
  "h-(--cell-size) w-full",
  "select-none text-center outline-none data-outside:pointer-events-none"
);

const cellTriggerClassName = cn(
  "cn-calendar-day-button relative isolate z-10 flex aspect-square size-auto w-full min-w-(--cell-size) flex-col gap-1 border-0 font-normal leading-none group-focus/day:relative group-focus/day:z-10 group-focus-visible/day:border-ring group-focus-visible/day:ring-[3px] group-focus-visible/day:ring-ring/50 data-in-range:rounded-none data-range-end:rounded-(--cell-radius) data-range-start:rounded-(--cell-radius) data-range-end:rounded-r-(--cell-radius) data-range-start:rounded-l-(--cell-radius) data-in-range:bg-muted data-range-end:bg-primary data-range-start:bg-primary data-in-range:text-foreground data-outside-range:text-muted-foreground data-range-end:text-primary-foreground data-range-start:text-primary-foreground dark:hover:text-foreground [&>span]:text-xs [&>span]:opacity-70 [&[data-selected]]:bg-primary [&[data-selected]]:text-primary-foreground [&[data-today]:not([data-selected])]:bg-muted [&[data-today]:not([data-selected])]:text-foreground",
  "inline-flex select-none items-center justify-center outline-none",
  "data-disabled:pointer-events-none data-disabled:opacity-50",
  "data-unavailable:pointer-events-none data-unavailable:line-through data-unavailable:opacity-50"
);

// The cell's own props go to the cell; the rest (`className`…) to the day it shows.
type DatePickerTableCellProps = Omit<
  React.ComponentProps<"span">,
  "children"
> & {
  children?: React.ReactNode;
  /** Kept for the other bases: a day can't be picked when `isDateUnavailable` says so. */
  disabled?: boolean;
  /** The day, or a month (1 to 12) or year in those views. */
  value: DateValue | number;
  /** Kept for the other bases: the table's offset says which month a day is in. */
  visibleRange?: unknown;
};

/** The attributes Ark's day trigger carries, from UI SDK's state for the day. */
const dayAttributes = (state: CalendarDayState, range: boolean) => ({
  // Days of the months around show, faded, and can't be picked.
  "data-disabled":
    (state.disabled && !state.unavailable) || state.outside ? "" : undefined,
  "data-in-range": range && state.inRange ? "" : undefined,
  "data-outside-range": state.outside ? "" : undefined,
  "data-range-end": range && state.rangeEnd ? "" : undefined,
  "data-range-start": range && state.rangeStart ? "" : undefined,
  "data-selected":
    state.selected && (!range || state.rangeStart || state.rangeEnd)
      ? ""
      : undefined,
  "data-today": state.today ? "" : undefined,
  "data-unavailable": state.unavailable ? "" : undefined,
});

export const DatePickerTableCell = (props: DatePickerTableCellProps) => {
  const {
    value,
    visibleRange: _visibleRange,
    disabled: _disabled,
    className,
    children,
    ...rest
  } = props;
  const shared = useShared("DatePickerTableCell");

  if (typeof value === "number") {
    return (
      <PeriodCell className={className} value={value}>
        {children}
      </PeriodCell>
    );
  }

  return (
    <CalendarDay className={cellClassName} value={value.toString()}>
      {(state) => (
        <span
          className={cn(cellTriggerClassName, className)}
          data-slot="calendar-table-cell-trigger"
          {...dayAttributes(state, shared.selectionMode === "range")}
          {...rest}
        >
          {children ?? state.label}
        </span>
      )}
    </CalendarDay>
  );
};

/** `YYYY-MM`, the month a date is in. */
const monthOf = (date: DateValue) => String(date).slice(0, 7);

/** A month (`YYYY-MM`) pulled inside `min` and `max`. */
const clampMonth = (month: string, shared: DatePickerShared) => {
  const min = shared.min && monthOf(shared.min);
  const max = shared.max && monthOf(shared.max);
  if (min && month < min) {
    return min;
  }
  return max && month > max ? max : month;
};

/** What a month or year cell shows: picked, inside a picked range, or out of bounds. */
const periodState = (
  shared: DatePickerShared,
  view: DatePickerView,
  value: number
) => {
  const { year } = shared.focusedValue;
  const key = view === "year" ? pad(value, 4) : `${pad(year, 4)}-${pad(value)}`;
  const of = (date: DateValue) =>
    view === "year" ? pad(date.year, 4) : monthOf(date);
  const picked = shared.value.map(of);
  const [start, end] = picked;
  const min = shared.min && of(shared.min);
  const max = shared.max && of(shared.max);
  const decade = year - (year % 10);

  return {
    disabled: Boolean((min && key < min) || (max && key > max)),
    focused:
      view === "year" ? value === year : value === shared.focusedValue.month,
    inRange:
      shared.selectionMode === "range" &&
      start !== undefined &&
      end !== undefined &&
      key >= start &&
      key <= end,
    outside: view === "year" && (value < decade || value > decade + 9),
    selected: picked.includes(key),
  };
};

/** A month or year cell's name: the whole month and its year, or the year. */
const periodLabel = (
  shared: DatePickerShared,
  view: DatePickerView,
  value: number
) =>
  view === "year"
    ? String(value)
    : new Intl.DateTimeFormat(shared.locale, {
        month: "long",
        timeZone: "UTC",
        year: "numeric",
      }).format(Date.UTC(shared.focusedValue.year, value - 1, 1));

/** How far a key moves in the month or year view: in months, or in years. */
const periodStep = (key: string, columns: number, rtl: boolean) => {
  switch (key) {
    case "ArrowRight":
      return rtl ? -1 : 1;
    case "ArrowLeft":
      return rtl ? 1 : -1;
    case "ArrowDown":
      return columns;
    case "ArrowUp":
      return -columns;
    default:
      return 0;
  }
};

/**
 * The month (`YYYY-MM`) a key moves the month or year view to: arrows by a
 * cell, Home and End to the first and last of the year or the decade, PageUp
 * and PageDown by a year or a decade, as Ark's grids move.
 */
const periodTarget = (
  view: DatePickerView,
  key: string,
  at: { columns: number; current: string; rtl: boolean }
) => {
  const year = Number(at.current.slice(0, 4));
  const month = at.current.slice(5, 7);
  const decade = year - (year % 10);
  const inYear = (to: number) => `${pad(to, 4)}-${month}`;
  const byMonths = (months: number) =>
    addMonths(`${at.current}-01`, months).slice(0, 7);
  const page = view === "year" ? 10 : 12;
  const step = periodStep(key, at.columns, at.rtl);

  switch (key) {
    case "Home":
      return view === "year" ? inYear(decade) : `${pad(year, 4)}-01`;
    case "End":
      return view === "year" ? inYear(decade + 9) : `${pad(year, 4)}-12`;
    case "PageDown":
      return view === "year" ? inYear(year + page) : byMonths(page);
    case "PageUp":
      return view === "year" ? inYear(year - page) : byMonths(-page);
    default:
      if (step === 0) {
        return;
      }
      return view === "year" ? inYear(year + step) : byMonths(step);
  }
};

/**
 * The month or year view's table: a grid the arrow keys move through, a month
 * or a year at a time, Home and End to the first and last of the year or the
 * decade, and PageUp and PageDown a year or a decade, as Ark's does. Enter or
 * Space picks the focused cell.
 */
const PeriodTable = (
  props: React.ComponentProps<"table"> & { view: DatePickerView }
) => {
  const { view, onKeyDown, children, ...rest } = props;
  const shared = useShared("DatePickerTable");
  const table = React.useRef<HTMLTableElement | null>(null);
  // The cell a key moved to, focused again until the picker leaves the month
  // it moved from: another year or decade renders new cells.
  const pending = React.useRef<{ from: string; value: number } | null>(null);

  const focusPending = () => {
    const target = pending.current;
    if (!target) {
      return;
    }
    table.current
      ?.querySelector<HTMLElement>(
        `[data-slot="calendar-table-cell-trigger"][data-value="${target.value}"]`
      )
      ?.focus({ preventScroll: true });
    if (monthOf(shared.focusedValue) !== target.from) {
      pending.current = null;
    }
  };

  React.useLayoutEffect(() => focusPending());

  const { year, month } = shared.focusedValue;
  const decade = year - (year % 10);
  const label = view === "year" ? `${decade} – ${decade + 9}` : String(year);

  const handleKeyDown = (event: React.KeyboardEvent<HTMLTableElement>) => {
    onKeyDown?.(event);
    if (
      event.defaultPrevented ||
      event.altKey ||
      event.ctrlKey ||
      event.metaKey
    ) {
      return;
    }
    const rtl = getComputedStyle(event.currentTarget).direction === "rtl";
    const columns =
      event.currentTarget.querySelector("tbody tr")?.children.length || 4;
    const current = `${pad(year, 4)}-${pad(month)}`;
    const target = periodTarget(view, event.key, {
      columns,
      current,
      rtl,
    });

    if (!target) {
      return;
    }
    event.preventDefault();
    const next = clampMonth(target, shared);
    pending.current = {
      from: current,
      value: Number(view === "year" ? next.slice(0, 4) : next.slice(5, 7)),
    };
    focusPending();
    if (next === current) {
      pending.current = null;
    } else {
      shared.setFocusedValue(parseDate(`${next}-01`));
    }
  };

  return (
    <table
      aria-label={label}
      aria-multiselectable={
        shared.selectionMode === "single" ? undefined : true
      }
      data-slot="calendar-table"
      data-view={view}
      onKeyDown={handleKeyDown}
      ref={table}
      // biome-ignore lint/a11y/noNoninteractiveElementToInteractiveRole: a grid the arrow keys move through, as Ark's table is.
      role="grid"
      {...rest}
    >
      {children}
    </table>
  );
};

/** A month or a year, in those views: picking it turns the calendar there and goes down a view. */
const PeriodCell = (props: {
  children?: React.ReactNode;
  className?: string;
  value: number;
}) => {
  const { value, className, children } = props;
  const shared = useShared("DatePickerTableCell");
  const view = React.useContext(ViewContext);
  const state = periodState(shared, view, value);
  const { year, month } = shared.focusedValue;

  return (
    // biome-ignore lint/a11y/useFocusableInteractive: a cell of the grid above; its button takes focus.
    <td
      aria-disabled={state.disabled || undefined}
      aria-selected={state.selected || state.inRange}
      className={cellClassName}
      data-slot="calendar-table-cell"
      // biome-ignore lint/a11y/noNoninteractiveElementToInteractiveRole: a cell of the grid above.
      role="gridcell"
    >
      <button
        aria-disabled={state.disabled || undefined}
        aria-label={periodLabel(shared, view, value)}
        className={cn(
          cellTriggerClassName,
          "aspect-auto h-(--cell-size) focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50",
          className
        )}
        data-disabled={state.disabled ? "" : undefined}
        data-focus={state.focused ? "" : undefined}
        data-in-range={state.inRange && !state.selected ? "" : undefined}
        data-outside-range={state.outside ? "" : undefined}
        data-selected={state.selected ? "" : undefined}
        data-slot="calendar-table-cell-trigger"
        data-value={value}
        data-view={view}
        onClick={() => {
          if (state.disabled) {
            return;
          }
          const target = clampMonth(
            view === "year"
              ? `${pad(value, 4)}-${pad(month)}`
              : `${pad(year, 4)}-${pad(value)}`,
            shared
          );
          if (target !== monthOf(shared.focusedValue)) {
            shared.setFocusedValue(parseDate(`${target}-01`));
          }
          shared.setView(view === "year" ? "month" : "day");
        }}
        tabIndex={state.focused ? 0 : -1}
        type="button"
      >
        {children ?? value}
      </button>
    </td>
  );
};

export const DatePickerWeekNumberHeaderCell = (
  props: React.ComponentProps<"th">
) => {
  const { className, ...rest } = props;

  return (
    <th
      className={cn(
        "h-(--cell-size) w-full min-w-(--cell-size)",
        "flex items-center justify-center",
        "select-none font-medium text-muted-foreground/64 text-xs",
        className
      )}
      data-slot="calendar-week-number-header-cell"
      scope="col"
      {...rest}
    />
  );
};

export const DatePickerWeekNumberCell = (
  props: React.ComponentProps<"th"> & {
    /** Kept for the other bases: the row's days. */
    week?: DateValue[];
    /** Kept for the other bases: the row's index. */
    weekIndex?: number;
  }
) => {
  const { className, week: _week, weekIndex: _weekIndex, ...rest } = props;

  return (
    <th
      className={cn(
        "h-(--cell-size) w-full min-w-(--cell-size)",
        "flex items-center justify-center",
        "select-none font-normal text-muted-foreground text-xs",
        className
      )}
      data-slot="calendar-week-number-cell"
      scope="row"
      {...rest}
    />
  );
};

interface DatePickerWeekDaysProps extends React.ComponentProps<"thead"> {
  /**
   * Weekday label width. `short` is two letters (`Su`), matching the other
   * calendar bases, or the whole short name where two letters would repeat
   * (Arabic and Hebrew short names share their first two).
   *
   * @default 'short'
   */
  format?: "narrow" | "short" | "long";
}

/** A weekday's header label in the given format (see `DatePickerWeekDaysProps`). */
const weekDayLabels = (locale: string, format: "narrow" | "short" | "long") => {
  const names = weekdayNames(locale, format, 0);
  if (format !== "short") {
    return names;
  }
  const initials = names.map((name) => name.slice(0, 2));
  return new Set(initials).size === names.length ? initials : names;
};

export const DatePickerWeekDays = (props: DatePickerWeekDaysProps) => {
  const { format = "short", ...rest } = props;
  const shared = useShared("DatePickerWeekDays");
  const grid = React.useContext(GridContext);
  const labels = weekDayLabels(shared.locale, format);

  return (
    <DatePickerTableHead {...rest}>
      <DatePickerTableRow>
        {shared.showWeekNumbers ? (
          <DatePickerWeekNumberHeaderCell aria-label="Week">
            Wk
          </DatePickerWeekNumberHeaderCell>
        ) : null}
        {(grid?.weekdays ?? []).map((weekday, index) => (
          <CalendarWeekday
            className={headerCellClassName}
            index={index}
            key={weekday}
          >
            {labels[weekday]}
          </CalendarWeekday>
        ))}
      </DatePickerTableRow>
    </DatePickerTableHead>
  );
};

/** The weeks of the table's month, a row each. */
const GridWeeks = (props: React.ComponentProps<"tbody">) => {
  const shared = useShared("DatePickerTableDays");
  const grid = React.useContext(GridContext);

  return (
    <DatePickerTableBody {...props}>
      {(grid?.weeks ?? []).map((week) => {
        const dates = week.map((cell) => cell.date);
        const number = isoWeek(dates);

        return (
          <DatePickerTableRow key={dates.join("-")}>
            {shared.showWeekNumbers ? (
              <DatePickerWeekNumberCell aria-label={`Week ${number}`}>
                {number}
              </DatePickerWeekNumberCell>
            ) : null}
            {week.map((cell) =>
              cell.hidden ? (
                <td className={cellClassName} key={cell.date} />
              ) : (
                <DatePickerTableCell
                  key={cell.date}
                  value={parseDate(cell.date)}
                />
              )
            )}
          </DatePickerTableRow>
        );
      })}
    </DatePickerTableBody>
  );
};

export const DatePickerTableDays = (props: React.ComponentProps<"tbody">) => {
  const { tabIndex: _tabIndex, ...rest } = props;

  return <GridWeeks {...rest} />;
};

interface DatePickerTableNextMonthProps extends React.ComponentProps<"tbody"> {
  /**
   * The number of months to offset
   *
   * @default 1
   */
  months?: number;
}

/** The days of a later month: its table shows the month `months` after the first. */
export const DatePickerTableNextMonth = (
  props: DatePickerTableNextMonthProps
) => {
  const { months: _months, tabIndex: _tabIndex, ...rest } = props;

  return <GridWeeks {...rest} />;
};

interface DatePickerTableMonthsProps extends React.ComponentProps<"tbody"> {
  /** How many months each row holds. */
  columns?: number;
  /** How month names are written: `short` (`Jan`) or `long` (`January`). */
  format?: "short" | "long";
}

const chunk = <T,>(items: T[], size: number) =>
  Array.from({ length: Math.ceil(items.length / size) }, (_, index) =>
    items.slice(index * size, index * size + size)
  );

export const DatePickerTableMonths = (props: DatePickerTableMonthsProps) => {
  const { columns = 4, format = "short", ...rest } = props;
  const shared = useShared("DatePickerTableMonths");

  return (
    <DatePickerTableBody {...rest}>
      {chunk(shared.getMonths({ format }), columns).map((months) => (
        <DatePickerTableRow key={months.map((month) => month.value).join("-")}>
          {months.map((month) => (
            <DatePickerTableCell key={month.value} value={month.value}>
              {month.label}
            </DatePickerTableCell>
          ))}
        </DatePickerTableRow>
      ))}
    </DatePickerTableBody>
  );
};

interface DatePickerTableYearsProps extends React.ComponentProps<"tbody"> {
  /** How many years each row holds. */
  columns?: number;
}

export const DatePickerTableYears = (props: DatePickerTableYearsProps) => {
  const { columns = 4, ...rest } = props;
  const shared = useShared("DatePickerTableYears");
  const { year } = shared.focusedValue;
  const decade = year - (year % 10);
  const years = Array.from({ length: 12 }, (_, index) => decade - 1 + index);

  return (
    <DatePickerTableBody {...rest}>
      {chunk(years, columns).map((row) => (
        <DatePickerTableRow key={row.join("-")}>
          {row.map((value) => (
            <DatePickerTableCell key={value} value={value}>
              {value}
            </DatePickerTableCell>
          ))}
        </DatePickerTableRow>
      ))}
    </DatePickerTableBody>
  );
};
