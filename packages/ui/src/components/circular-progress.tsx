"use client";

import {
  ProgressLabel as ProgressLabelPrimitive,
  Progress as ProgressPrimitive,
  ProgressValue as ProgressValuePrimitive,
} from "@ui-sdk/react/progress";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";

/** shadcn/ui's shape: a class string, plain styles and children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children" | "style"> & {
  className?: string;
  children?: React.ReactNode;
  style?: React.CSSProperties;
};

export type CircularProgressState = "indeterminate" | "loading" | "complete";

export interface CircularProgressValueTranslationDetails {
  formatter: Intl.NumberFormat;
  max: number;
  min: number;
  percent: number;
  value: number | null;
}

export interface UseCircularProgressProps {
  /**
   * The value at first, when uncontrolled.
   *
   * @default halfway between `min` and `max`
   */
  defaultValue?: number | null;
  /**
   * How the value reads, for screen readers and `CircularProgressValue`.
   *
   * @default { style: "percent" }
   */
  formatOptions?: Intl.NumberFormatOptions;
  /** The locale the value is formatted in. Defaults to the page's language. */
  locale?: string;
  /** @default 100 */
  max?: number;
  /** @default 0 */
  min?: number;
  /** Runs when `setValue`, `setToMax` or `setToMin` changes the value. */
  onValueChange?: (details: { value: number | null }) => void;
  /** What screen readers announce for the value, when the formatted value says too little. */
  translations?: {
    value?: (details: CircularProgressValueTranslationDetails) => string;
  };
  /** How far the task has come. `null` while it's under way but how far is unknown. */
  value?: number | null;
}

/** What `useCircularProgress` returns, for `CircularProgressRootProvider`. */
export interface CircularProgressApi {
  indeterminate: boolean;
  max: number;
  min: number;
  /** Where the value sits between `min` and `max`, from 0 to 100, or -1 while indeterminate. */
  percent: number;
  /** The percent, formatted. Empty while indeterminate. */
  percentAsString: string;
  setToMax: () => void;
  setToMin: () => void;
  setValue: (value: number | null) => void;
  /** Whether the task is under way, done, or of unknown progress. */
  state: CircularProgressState;
  value: number | null;
  /** The value as screen readers hear it. */
  valueAsString: string;
}

/** What each api's root passes on to UI SDK's Progress. */
const formats = new WeakMap<
  CircularProgressApi,
  Pick<UseCircularProgressProps, "formatOptions" | "locale" | "translations">
>();

const clampValue = (
  value: number | null | undefined,
  min: number,
  max: number
) =>
  value === null || value === undefined
    ? null
    : Math.min(max, Math.max(min, value));

const percentOf = (value: number | null, min: number, max: number) =>
  value === null || max === min ? -1 : ((value - min) / (max - min)) * 100;

export const useCircularProgress = (
  props: UseCircularProgressProps = {}
): CircularProgressApi => {
  const {
    value,
    min = 0,
    max = 100,
    defaultValue = min + (max - min) / 2,
    onValueChange,
    formatOptions,
    locale,
    translations,
  } = props;
  const [own, setOwn] = React.useState(() =>
    clampValue(defaultValue, min, max)
  );
  const current = clampValue(value === undefined ? own : value, min, max);
  const controlled = value !== undefined;
  const changed = React.useRef(onValueChange);
  changed.current = onValueChange;

  const setValue = React.useCallback(
    (next: number | null) => {
      const clamped = clampValue(next, min, max);
      if (!controlled) {
        setOwn(clamped);
      }
      changed.current?.({ value: clamped });
    },
    [controlled, max, min]
  );

  const api = React.useMemo(() => {
    const formatter = new Intl.NumberFormat(
      locale,
      formatOptions ?? { style: "percent" }
    );
    const percent = percentOf(current, min, max);
    const percentAsString =
      current === null ? "" : formatter.format(percent / 100);
    let valueAsString = "loading...";
    if (translations?.value) {
      valueAsString = translations.value({
        formatter,
        max,
        min,
        percent,
        value: current,
      });
    } else if (current !== null) {
      valueAsString =
        formatter.resolvedOptions().style === "percent"
          ? percentAsString
          : formatter.format(current);
    }
    let state: CircularProgressState = "loading";
    if (current === null) {
      state = "indeterminate";
    } else if (current === max) {
      state = "complete";
    }
    return {
      indeterminate: current === null,
      max,
      min,
      percent,
      percentAsString,
      setToMax: () => setValue(max),
      setToMin: () => setValue(min),
      setValue,
      state,
      value: current,
      valueAsString,
    };
  }, [current, formatOptions, locale, max, min, setValue, translations]);
  formats.set(api, { formatOptions, locale, translations });
  return api;
};

const CircularProgressApiContext =
  React.createContext<CircularProgressApi | null>(null);

export const useCircularProgressContext = () => {
  const api = React.useContext(CircularProgressApiContext);
  if (!api) {
    throw new Error(
      "CircularProgress parts must be used within CircularProgress or CircularProgressRootProvider"
    );
  }
  return api;
};

export const CircularProgressContext = (props: {
  children: (api: CircularProgressApi) => React.ReactNode;
}) => <>{props.children(useCircularProgressContext())}</>;

const DEFAULT_SIZE = 32;
const DEFAULT_THICKNESS = 4;

interface CircularProgressSizeProps {
  /**
   * Width and height of the circle, in pixels.
   *
   * @default 32
   */
  size?: number;
  /**
   * Stroke width of the circle, in pixels.
   *
   * @default 4
   */
  thickness?: number;
}

const circularProgressRootClassName = cn(
  "group/circular-progress",
  "relative",
  "inline-flex flex-col items-center justify-center"
);

const sizeStyle = (size: number, thickness: number) =>
  ({
    "--size": `${size}px`,
    "--thickness": `${thickness}px`,
  }) as React.CSSProperties;

type RootElementProps = Omit<
  WithClassName<React.ComponentProps<typeof ProgressPrimitive>>,
  keyof UseCircularProgressProps | "format" | "getValueLabel"
> &
  CircularProgressSizeProps;

const CircularProgressFrame = (
  props: RootElementProps & { api: CircularProgressApi }
) => {
  const {
    api,
    "aria-label": ariaLabel,
    "aria-labelledby": ariaLabelledBy,
    size = DEFAULT_SIZE,
    thickness = DEFAULT_THICKNESS,
    className,
    style,
    children,
    ...rest
  } = props;
  const { formatOptions, locale, translations } = formats.get(api) ?? {};
  const translate = translations?.value;

  return (
    <CircularProgressApiContext.Provider value={api}>
      <ProgressPrimitive
        // The root is the progressbar. With no name of its own, it's named by
        // its value, as on the other bases; a label part's reference outranks this.
        aria-label={
          ariaLabel ??
          (ariaLabelledBy === undefined ? api.valueAsString : undefined)
        }
        aria-labelledby={ariaLabelledBy}
        className={cn(circularProgressRootClassName, className)}
        data-state={api.state}
        format={formatOptions}
        getValueLabel={
          translate &&
          ((value, details) =>
            translate({
              formatter: new Intl.NumberFormat(
                locale,
                formatOptions ?? { style: "percent" }
              ),
              max: details.max,
              min: details.min,
              percent: details.percent ?? -1,
              value,
            }))
        }
        locale={locale}
        max={api.max}
        min={api.min}
        style={{ ...sizeStyle(size, thickness), ...style }}
        value={api.value}
        {...rest}
      >
        {children}
        <CircularProgressTrack size={size} thickness={thickness} />
      </ProgressPrimitive>
    </CircularProgressApiContext.Provider>
  );
};

export const CircularProgress = (
  props: UseCircularProgressProps &
    RootElementProps & {
      /**
       * Shows indeterminate progress (`value={null}`).
       *
       * @default false
       */
      indeterminate?: boolean;
    }
) => {
  const {
    value,
    defaultValue,
    min,
    max,
    onValueChange,
    formatOptions,
    locale,
    translations,
    indeterminate = false,
    ...rest
  } = props;
  const api = useCircularProgress({
    defaultValue,
    formatOptions,
    locale,
    max,
    min,
    onValueChange,
    translations,
    value: indeterminate ? null : value,
  });

  return <CircularProgressFrame api={api} {...rest} />;
};

export const CircularProgressRootProvider = (
  props: RootElementProps & { value: CircularProgressApi }
) => {
  const { value, ...rest } = props;

  return <CircularProgressFrame api={value} {...rest} />;
};

const circleStyle = {
  "--radius": "calc(var(--size) / 2 - var(--thickness) / 2)",
  cx: "calc(var(--size) / 2)",
  cy: "calc(var(--size) / 2)",
  fill: "transparent",
  r: "var(--radius)",
  strokeWidth: "var(--thickness)",
} as React.CSSProperties;

/** The ring. The root holds the progressbar's role and name, so the ring is only drawn. */
export const CircularProgressTrack = (
  props: Omit<React.ComponentProps<"svg">, "children"> &
    CircularProgressSizeProps
) => {
  const {
    size = DEFAULT_SIZE,
    thickness = DEFAULT_THICKNESS,
    className,
    style,
    ...rest
  } = props;
  const { indeterminate, percent, state, value } = useCircularProgressContext();

  return (
    <svg
      aria-hidden="true"
      className={cn(
        "block",
        "pointer-events-none",
        "overflow-visible",
        "motion-reduce:animate-none!",
        // `motion-safe:`, since the group variant outranks the line above
        // and would keep the ring turning under reduced motion.
        "motion-safe:group-data-[state=indeterminate]/circular-progress:animate-spin!",
        className
      )}
      data-slot="circular-progress-circle"
      data-state={state}
      style={{
        ...sizeStyle(size, thickness),
        height: "var(--size)",
        width: "var(--size)",
        ...style,
      }}
      {...rest}
    >
      <circle
        className="stroke-input"
        data-slot="circular-progress-track"
        style={circleStyle}
      />
      <circle
        className={cn(
          "stroke-primary",
          "[stroke-linecap:round]",
          "transition-[stroke-dashoffset] duration-300 ease-out",
          "motion-reduce:transition-none!",
          "data-[state=indeterminate]:[stroke-dasharray:calc(var(--circumference)*0.3)_var(--circumference)]"
        )}
        data-slot="circular-progress-range"
        data-state={state}
        opacity={value === 0 ? 0 : undefined}
        style={
          {
            ...circleStyle,
            "--circumference": "calc(2 * 3.14159 * var(--radius))",
            "--percent": percent,
            strokeDasharray: indeterminate ? undefined : "var(--circumference)",
            strokeDashoffset:
              "calc(var(--circumference) * ((100 - var(--percent)) / 100))",
            transform: "rotate(-90deg)",
            transformOrigin: "center",
          } as React.CSSProperties
        }
      />
    </svg>
  );
};

export const CircularProgressValue = (
  props: WithClassName<React.ComponentProps<typeof ProgressValuePrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <ProgressValuePrimitive
      className={cn(
        "absolute bottom-0",
        "flex size-(--size) items-center justify-center",
        "font-medium text-xs tabular-nums",
        "pointer-events-none",
        className
      )}
      {...rest}
    />
  );
};

export const CircularProgressLabel = (
  props: WithClassName<React.ComponentProps<typeof ProgressLabelPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <ProgressLabelPrimitive
      className={cn("font-medium text-sm", className)}
      {...rest}
    />
  );
};

export const CircularProgressView = (
  props: React.ComponentProps<"span"> & { state: CircularProgressState }
) => {
  const { className, state, ...rest } = props;
  const progress = useCircularProgressContext();

  return (
    <span
      className={cn("text-muted-foreground text-sm", className)}
      data-slot="circular-progress-view"
      data-state={state}
      hidden={state !== progress.state}
      {...rest}
    />
  );
};
