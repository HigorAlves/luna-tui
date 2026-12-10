"use client";

import {
  type ComponentProps,
  createContext,
  useContext,
  useEffect,
  useState,
} from "react";
import { cn } from "@hardness/ui/lib/utils";

interface RelativeTimeContextValue {
  dateFormatOptions?: Intl.DateTimeFormatOptions;
  locale: string;
  /** The moment every zone shows; none until the page runs, which knows the time. */
  time: Date | null;
  timeFormatOptions?: Intl.DateTimeFormatOptions;
}

const RelativeTimeContext = createContext<RelativeTimeContextValue>({
  locale: "en-US",
  time: null,
});

const RelativeTimeZoneContext = createContext<{ zone: string }>({
  zone: "UTC",
});

const DATE_OPTIONS: Intl.DateTimeFormatOptions = { dateStyle: "long" };

const TIME_OPTIONS: Intl.DateTimeFormatOptions = {
  hour: "2-digit",
  minute: "2-digit",
  second: "2-digit",
};

/** What `Intl` already rejected, so a bad zone warns once, not on every tick. */
const warned = new Set<string>();

/**
 * A moment in a zone, with the given options; a dash before the time is
 * known, and for a zone or locale `Intl` doesn't know.
 */
const formatIn = (
  time: Date | null,
  zone: string,
  locale: string,
  options: Intl.DateTimeFormatOptions
) => {
  if (time === null) {
    return "—";
  }
  try {
    return new Intl.DateTimeFormat(locale, {
      ...options,
      timeZone: zone,
    }).format(time);
  } catch (error) {
    // A misspelled zone, or one read from user settings, throws a
    // RangeError: its row shows a dash rather than the render failing,
    // which on the server would fail the whole page.
    if (!(error instanceof RangeError)) {
      throw error;
    }
    if (!warned.has(error.message)) {
      warned.add(error.message);
      console.warn(`RelativeTime: ${error.message}`);
    }
    return "—";
  }
};

/** The wait until the next whole second, so every zone turns over on the second. */
const untilNextSecond = (now: number | null) =>
  now === null ? 0 : 1000 - (Date.now() % 1000);

interface RelativeTimeProps extends ComponentProps<"div"> {
  /** Options for each zone's date (`Intl.DateTimeFormat`). @default { dateStyle: "long" } */
  dateFormatOptions?: Intl.DateTimeFormatOptions;
  /**
   * The locale dates and times are written in. Fixed by default, so the
   * server and the browser write them the same way.
   *
   * @default "en-US"
   */
  locale?: string;
  /** Called with the new time on every tick of the live clock. */
  onValueChange?: (value: Date) => void;
  /** Options for each zone's time (`Intl.DateTimeFormat`). @default { hour: "2-digit", minute: "2-digit", second: "2-digit" } */
  timeFormatOptions?: Intl.DateTimeFormatOptions;
  /** A fixed moment to show in every zone. Without it, the clock is live and ticks each second. */
  value?: Date;
}

export const RelativeTime = (props: RelativeTimeProps) => {
  const {
    className,
    dateFormatOptions,
    locale = "en-US",
    onValueChange,
    timeFormatOptions,
    value,
    ...rest
  } = props;
  // The time when last read: none on the server, which can't know it.
  const [now, setNow] = useState<number | null>(null);
  const isLive = value === undefined;

  // One timer for the whole clock: read the time at once, then on each second.
  useEffect(() => {
    if (!isLive) {
      return;
    }
    const timer = setTimeout(() => {
      const next = Date.now();
      setNow(next);
      onValueChange?.(new Date(next));
    }, untilNextSecond(now));
    return () => clearTimeout(timer);
  }, [isLive, now, onValueChange]);

  return (
    <RelativeTimeContext.Provider
      value={{
        dateFormatOptions,
        locale,
        time: value ?? (now === null ? null : new Date(now)),
        timeFormatOptions,
      }}
    >
      <div
        className={cn("grid gap-2 text-sm", className)}
        data-slot="relative-time"
        {...rest}
      />
    </RelativeTimeContext.Provider>
  );
};

interface RelativeTimeZoneProps extends ComponentProps<"div"> {
  /** The IANA time zone this row shows, such as `Europe/Paris`. */
  zone: string;
}

export const RelativeTimeZone = (props: RelativeTimeZoneProps) => {
  const { className, zone, ...rest } = props;

  return (
    <RelativeTimeZoneContext.Provider value={{ zone }}>
      <div
        className={cn(
          "flex min-w-0 items-center justify-between gap-4 text-xs",
          className
        )}
        data-slot="relative-time-zone"
        data-zone={zone}
        {...rest}
      />
    </RelativeTimeZoneContext.Provider>
  );
};

export const RelativeTimeZoneLabel = (props: ComponentProps<"span">) => {
  const { className, ...rest } = props;

  return (
    <span
      className={cn(
        "inline-flex h-5 shrink-0 items-center justify-center rounded-sm bg-secondary px-1.5 font-medium font-mono text-[0.6875rem] text-secondary-foreground",
        className
      )}
      data-slot="relative-time-zone-label"
      {...rest}
    />
  );
};

export const RelativeTimeZoneDate = (props: ComponentProps<"span">) => {
  const { className, ...rest } = props;
  const clock = useContext(RelativeTimeContext);
  const { zone } = useContext(RelativeTimeZoneContext);

  return (
    <span
      className={cn("truncate", className)}
      data-slot="relative-time-zone-date"
      dir="auto"
      {...rest}
    >
      {formatIn(
        clock.time,
        zone,
        clock.locale,
        clock.dateFormatOptions ?? DATE_OPTIONS
      )}
    </span>
  );
};

export const RelativeTimeZoneDisplay = (
  props: Omit<ComponentProps<"time">, "dateTime">
) => {
  const { className, ...rest } = props;
  const clock = useContext(RelativeTimeContext);
  const { zone } = useContext(RelativeTimeZoneContext);

  return (
    <time
      className={cn("shrink-0 text-muted-foreground tabular-nums", className)}
      data-slot="relative-time-zone-display"
      dateTime={clock.time?.toISOString()}
      dir="auto"
      {...rest}
    >
      {formatIn(
        clock.time,
        zone,
        clock.locale,
        clock.timeFormatOptions ?? TIME_OPTIONS
      )}
    </time>
  );
};
