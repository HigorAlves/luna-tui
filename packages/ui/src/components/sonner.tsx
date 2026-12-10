"use client";

import {
  createToaster as createRegionToaster,
  ToastAction,
  ToastClose,
  type ToastData,
  ToastDescription,
  type ToastDismissDetails,
  Toast as ToastPrimitive,
  type Toaster as ToastQueue,
  ToastRegion,
  ToastTitle,
  type ToastType,
} from "@ui-sdk/react/toast";
import {
  CircleCheckIcon,
  InfoIcon,
  Loader2Icon,
  OctagonXIcon,
  TriangleAlertIcon,
  XIcon,
} from "lucide-react";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";
import {
  usePopupContainer,
  usePreviewPortal,
} from "@hardness/ui/lib/preview-frame";

type Position =
  | "top-left"
  | "top-center"
  | "top-right"
  | "bottom-left"
  | "bottom-center"
  | "bottom-right";

type ToastTypes =
  | "normal"
  | "action"
  | "success"
  | "info"
  | "warning"
  | "error"
  | "loading"
  | "default";

type Theme = "light" | "dark" | "system";

type Content = (() => React.ReactNode) | React.ReactNode;

export interface Action {
  actionButtonStyle?: React.CSSProperties;
  label: React.ReactNode;
  onClick: (event: React.MouseEvent<HTMLButtonElement, MouseEvent>) => void;
}

export interface ToastClassnames {
  actionButton?: string;
  cancelButton?: string;
  closeButton?: string;
  content?: string;
  default?: string;
  description?: string;
  error?: string;
  icon?: string;
  info?: string;
  loader?: string;
  loading?: string;
  success?: string;
  title?: string;
  toast?: string;
  warning?: string;
}

export interface ToastIcons {
  close?: React.ReactNode;
  error?: React.ReactNode;
  info?: React.ReactNode;
  loading?: React.ReactNode;
  success?: React.ReactNode;
  warning?: React.ReactNode;
}

/** A toast's options, as `toast(message, options)` takes them. */
export interface ExternalToast {
  /** A button that does something, like Undo; it closes the toast unless `onClick` calls `preventDefault()`. */
  action?: Action | React.ReactNode;
  actionButtonStyle?: React.CSSProperties;
  /** A button that closes the toast, like Cancel. */
  cancel?: Action | React.ReactNode;
  cancelButtonStyle?: React.CSSProperties;
  className?: string;
  classNames?: ToastClassnames;
  closeButton?: boolean;
  description?: Content;
  descriptionClassName?: string;
  /**
   * Whether swiping, Escape, the close button and the cancel button close it.
   *
   * @default true
   */
  dismissible?: boolean;
  /** How long it shows, in ms. `Infinity` keeps it until it's closed. */
  duration?: number;
  /** Replaces the type's icon; `null` shows none. */
  icon?: React.ReactNode;
  /** Updates the toast with this id when it's still showing. */
  id?: number | string;
  invert?: boolean;
  /** Runs when its timer closes it. */
  onAutoClose?: (toast: ToastT) => void;
  /** Runs when it's swiped away, closed with its close button or Escape, or dismissed with `toast.dismiss()`. */
  onDismiss?: (toast: ToastT) => void;
  position?: Position;
  richColors?: boolean;
  style?: React.CSSProperties;
  testId?: string;
  unstyled?: boolean;
}

export interface ToastT extends Omit<ExternalToast, "id"> {
  id: number | string;
  jsx?: React.ReactNode;
  promise?: boolean;
  title?: Content;
  type?: ToastTypes;
}

type PromiseResult<Value> =
  | React.ReactNode
  | (ExternalToast & { message: React.ReactNode })
  | ((
      value: Value
    ) =>
      | React.ReactNode
      | (ExternalToast & { message: React.ReactNode })
      | Promise<
          React.ReactNode | (ExternalToast & { message: React.ReactNode })
        >);

type PromiseData<Value> = Omit<ExternalToast, "description"> & {
  description?:
    | React.ReactNode
    | ((value: unknown) => React.ReactNode | Promise<React.ReactNode>);
  // biome-ignore lint/suspicious/noExplicitAny: sonner types a rejection as any, so a handler can name its error's type.
  error?: PromiseResult<any>;
  finally?: () => void | Promise<void>;
  loading?: React.ReactNode;
  success?: PromiseResult<Value>;
};

const positions: Position[] = [
  "top-left",
  "top-center",
  "top-right",
  "bottom-left",
  "bottom-center",
  "bottom-right",
];

/** A mounted `Toaster`: its defaults, and where it portals (its container, its preview or the page). */
interface ToasterClaim {
  duration?: number;
  place: unknown;
  position: Position;
}

/**
 * The mounted Toasters, oldest first. The oldest sets the defaults, and each
 * position's region is rendered by the oldest Toaster that has it, so a page
 * with several Toasters shows each toast once; when one unmounts, the next
 * takes over.
 */
let toasters: readonly ToasterClaim[] = [];

/** The defaults for the toasts that don't say: the oldest mounted Toaster's. */
const settings = () => ({
  duration: toasters[0]?.duration,
  position: toasters[0]?.position ?? "bottom-right",
});

/** One UI SDK queue per position, each shown by its own region. */
const queues = new Map<Position, ToastQueue<React.ReactNode>>();

const queueAt = (position: Position) => {
  let queue = queues.get(position);
  if (!queue) {
    queue = createRegionToaster<React.ReactNode>();
    queues.set(position, queue);
  }
  return queue;
};

/** The positions toasts have used, so a region stays at each. */
let used: readonly Position[] = [];
const listeners = new Set<() => void>();

const notify = () => {
  for (const listener of listeners) {
    listener();
  }
};

const use = (position: Position) => {
  if (used.includes(position)) {
    return;
  }
  used = [...used, position];
  notify();
};

const isAction = (value: unknown): value is Action =>
  typeof value === "object" &&
  value !== null &&
  !React.isValidElement(value) &&
  "label" in value &&
  "onClick" in value;

const show = (content: Content) =>
  typeof content === "function" ? content() : content;

interface Showing {
  position: Position;
  queue: ToastQueue<React.ReactNode>;
  record: ToastT;
}

/** The queue showing a toast, and its record. */
const find = (key: string): Showing | undefined => {
  for (const [position, queue] of queues) {
    const item = queue.toasts().find((entry) => entry.id === key);
    if (item) {
      return { position, queue, record: item.data as ToastT };
    }
  }
};

/** Toasts closed by their cancel button, which runs neither `onDismiss` nor `onAutoClose`. */
const canceled = new Set<string>();

const closed = (record: ToastT, details: ToastDismissDetails) => {
  const key = String(record.id);
  if (canceled.delete(key) || details.reason === "action") {
    return;
  }
  if (details.reason === "timeout") {
    record.onAutoClose?.(record);
  } else {
    record.onDismiss?.(record);
  }
};

const queueType = (type: ToastTypes | undefined): ToastType =>
  type === "success" ||
  type === "error" ||
  type === "info" ||
  type === "warning" ||
  type === "loading"
    ? type
    : "default";

let count = 0;

const create = (
  type: ToastTypes,
  title: Content | undefined,
  data: ExternalToast = {},
  jsx?: React.ReactNode
) => {
  count += 1;
  const id = data.id ?? count;
  const key = String(id);
  const showing = find(key);
  const record: ToastT = {
    ...showing?.record,
    ...data,
    id,
    jsx,
    title,
    type,
  };
  const defaults = settings();
  const position = showing?.position ?? data.position ?? defaults.position;
  use(position);
  const queue = showing?.queue ?? queueAt(position);
  const loading = type === "loading";
  const options = {
    action: isAction(record.action)
      ? { label: record.action.label }
      : undefined,
    data: record,
    dismissible: record.dismissible ?? true,
    duration: loading
      ? Number.POSITIVE_INFINITY
      : (record.duration ?? defaults.duration ?? 4000),
    id: key,
    onDismiss: (details: ToastDismissDetails) => closed(record, details),
    type: queueType(type),
  };
  if (showing) {
    queue.update(key, options);
  } else {
    queue(options);
  }
  return id;
};

/** A message, or a message with options (`{ message, ...options }`). */
const resultOf = (
  value: unknown
): { message: React.ReactNode; options: ExternalToast } => {
  if (
    value &&
    typeof value === "object" &&
    !React.isValidElement(value) &&
    "message" in value
  ) {
    const { message, ...options } = value as ExternalToast & {
      message: React.ReactNode;
    };
    return { message, options };
  }
  return { message: value as React.ReactNode, options: {} };
};

const isFailedResponse = (value: unknown): value is Response =>
  typeof Response !== "undefined" && value instanceof Response && !value.ok;

const promise = <Value,>(
  running: Promise<Value> | (() => Promise<Value>),
  data: PromiseData<Value> = {}
) => {
  const {
    loading,
    success,
    error,
    description,
    finally: done,
    ...options
  } = data;
  let id: number | string | undefined;
  if (loading !== undefined) {
    id = create("loading", loading, {
      ...options,
      description: typeof description === "function" ? undefined : description,
    });
  }
  const settle = async (
    type: "success" | "error",
    message: PromiseResult<never> | undefined,
    value: unknown
  ) => {
    if (message === undefined) {
      if (id !== undefined) {
        dismiss(id);
      }
      return;
    }
    const result = resultOf(
      typeof message === "function" ? await message(value as never) : message
    );
    const text =
      typeof description === "function"
        ? await description(value)
        : description;
    id = create(type, result.message, {
      ...options,
      description: text,
      ...result.options,
      id,
    });
  };
  // A function that throws before it returns a promise counts as a rejection,
  // as in UI SDK's own `toast.promise`.
  const started = new Promise<Value>((resolve) =>
    resolve(typeof running === "function" ? running() : running)
  );
  const settled = started.then(
    async (value) => {
      if (isFailedResponse(value)) {
        await settle("error", error, value);
        return { ok: false as const, value };
      }
      await settle("success", success, value);
      return { ok: true as const, value };
    },
    async (reason: unknown) => {
      await settle("error", error, reason);
      return { ok: false as const, value: reason };
    }
  );
  settled.finally(() => done?.());

  return {
    unwrap: () =>
      settled.then((outcome) =>
        outcome.ok ? outcome.value : Promise.reject(outcome.value)
      ) as Promise<Value>,
  };
};

const dismiss = (id?: number | string) => {
  for (const queue of queues.values()) {
    queue.dismiss(id === undefined ? undefined : String(id));
  }
  return id ?? "";
};

const getToasts = () =>
  [...queues.values()].flatMap((queue) =>
    queue.toasts().map((item) => item.data as ToastT)
  );

type Message = (title: Content, data?: ExternalToast) => number | string;

/**
 * Shows a toast: `toast("Saved")`, `toast.success(...)`, `toast.promise(save(),
 * { loading, success, error })`. A mounted `Toaster` shows it.
 */
export const toast = Object.assign(
  ((title, data) => create("default", title, data)) as Message,
  {
    custom: (
      jsx: (id: number | string) => React.ReactElement,
      data?: ExternalToast
    ) => {
      const id = data?.id ?? count + 1;
      return create("default", undefined, { ...data, id }, jsx(id));
    },
    dismiss,
    error: ((title, data) => create("error", title, data)) as Message,
    getHistory: getToasts,
    getToasts,
    info: ((title, data) => create("info", title, data)) as Message,
    loading: ((title, data) => create("loading", title, data)) as Message,
    message: ((title, data) => create("normal", title, data)) as Message,
    promise,
    success: ((title, data) => create("success", title, data)) as Message,
    warning: ((title, data) => create("warning", title, data)) as Message,
  }
);

export const createToaster = () => toast;

/** The page's theme: a `dark` or `light` class on <html>, else its `color-scheme`, else the system's. */
const readPageTheme = (): "light" | "dark" => {
  const root = document.documentElement;
  if (root.classList.contains("dark")) {
    return "dark";
  }
  if (root.classList.contains("light")) {
    return "light";
  }
  const scheme = root.style.colorScheme;
  if (scheme === "dark" || scheme === "light") {
    return scheme;
  }
  return window.matchMedia("(prefers-color-scheme: dark)").matches
    ? "dark"
    : "light";
};

const readServerTheme = () => "light" as const;

const watchPageTheme = (onChange: () => void) => {
  const observer = new MutationObserver(onChange);
  observer.observe(document.documentElement, {
    attributeFilter: ["class", "style"],
    attributes: true,
  });
  const media = window.matchMedia("(prefers-color-scheme: dark)");
  media.addEventListener("change", onChange);

  return () => {
    observer.disconnect();
    media.removeEventListener("change", onChange);
  };
};

const readDirection = () =>
  getComputedStyle(document.documentElement).direction === "rtl"
    ? "rtl"
    : "ltr";

const readServerDirection = () => "ltr" as const;

const watchDirection = (onChange: () => void) => {
  const observer = new MutationObserver(onChange);
  observer.observe(document.documentElement, {
    attributeFilter: ["dir"],
    attributes: true,
  });
  return () => observer.disconnect();
};

const watchRegions = (onChange: () => void) => {
  listeners.add(onChange);
  return () => {
    listeners.delete(onChange);
  };
};

const PAGE = {};

/**
 * The regions a Toaster renders, as `own:<positions>` (where it portals),
 * `page:<positions>` (in the body: the Toasters sit in different previews,
 * none of which is the place) or `""`. A position is rendered by the oldest
 * Toaster with it as its own, or, once a toast has used it, by the oldest.
 */
const regionsOf = (self: ToasterClaim, position: Position, place: unknown) => {
  const all = toasters.includes(self) ? toasters : [...toasters, self];
  const has = (claim: ToasterClaim, at: Position) =>
    used.includes(at) || (claim === self ? position : claim.position) === at;
  const mine = positions.filter(
    (at) => all.find((claim) => has(claim, at)) === self
  );
  if (mine.length === 0) {
    return "";
  }
  const shared = all.every((claim) => claim === self || claim.place === place);
  return `${shared ? "own" : "page"}:${mine.join(",")}`;
};

/** Claims a place among the mounted Toasters, and returns the regions it renders. */
const useRegions = (
  claim: Omit<ToasterClaim, "place">,
  place: unknown
): { page: boolean; regions: Position[] } => {
  const { duration, position } = claim;
  const [self] = React.useState<ToasterClaim>(() => ({
    duration,
    place,
    position,
  }));
  const regions = React.useSyncExternalStore(
    watchRegions,
    () => regionsOf(self, position, place),
    // Its own position on the server and while hydrating, whatever toasts
    // used; the extra Toasters step back once mounted, before the browser paints.
    () => `own:${position}`
  );

  React.useLayoutEffect(() => {
    toasters = [...toasters, self];
    notify();
    return () => {
      toasters = toasters.filter((other) => other !== self);
      notify();
    };
  }, [self]);

  React.useLayoutEffect(() => {
    if (
      self.duration !== duration ||
      self.place !== place ||
      self.position !== position
    ) {
      Object.assign(self, { duration, place, position });
      notify();
    }
  }, [duration, place, position, self]);

  const [mode, list] = regions.split(":");
  return {
    page: mode === "page",
    regions: list ? (list.split(",") as Position[]) : [],
  };
};

type Offset =
  | {
      bottom?: string | number;
      left?: string | number;
      right?: string | number;
      top?: string | number;
    }
  | string
  | number;

const offsetVariables = (
  offset: Offset | undefined,
  mobileOffset: Offset | undefined
) => {
  const variables: Record<string, string> = {};
  const sides = ["top", "right", "bottom", "left"] as const;
  for (const [prefix, value, fallback] of [
    ["--offset", offset, "24px"],
    ["--mobile-offset", mobileOffset, "16px"],
  ] as const) {
    for (const side of sides) {
      const own = typeof value === "object" ? value[side] : value;
      const length = typeof own === "number" ? `${own}px` : own;
      variables[`${prefix}-${side}`] = length ?? fallback;
    }
  }
  return variables;
};

/** sonner's palette for `richColors` and the theme's own touches. */
const themeVariables = {
  dark: {
    "--error-bg": "hsl(358, 76%, 10%)",
    "--error-border": "hsl(357, 89%, 16%)",
    "--error-text": "hsl(358, 100%, 81%)",
    "--info-bg": "hsl(215, 100%, 6%)",
    "--info-border": "hsl(223, 43%, 17%)",
    "--info-text": "hsl(216, 87%, 65%)",
    "--success-bg": "hsl(150, 100%, 6%)",
    "--success-border": "hsl(147, 100%, 12%)",
    "--success-text": "hsl(150, 86%, 65%)",
    "--warning-bg": "hsl(64, 100%, 6%)",
    "--warning-border": "hsl(60, 100%, 9%)",
    "--warning-text": "hsl(46, 87%, 65%)",
  },
  light: {
    "--error-bg": "hsl(359, 100%, 97%)",
    "--error-border": "hsl(359, 100%, 94%)",
    "--error-text": "hsl(360, 100%, 45%)",
    "--info-bg": "hsl(208, 100%, 97%)",
    "--info-border": "hsl(221, 91%, 93%)",
    "--info-text": "hsl(210, 92%, 45%)",
    "--success-bg": "hsl(143, 85%, 96%)",
    "--success-border": "hsl(145, 92%, 87%)",
    "--success-text": "hsl(140, 100%, 27%)",
    "--warning-bg": "hsl(49, 100%, 97%)",
    "--warning-border": "hsl(49, 91%, 84%)",
    "--warning-text": "hsl(31, 92%, 45%)",
  },
};

const invertVariables = {
  dark: {
    "--normal-bg": "#fff",
    "--normal-border": "hsl(0, 0%, 95.1%)",
    "--normal-text": "hsl(0, 0%, 9%)",
  },
  light: {
    "--normal-bg": "#000",
    "--normal-border": "hsl(0, 0%, 20%)",
    "--normal-text": "hsl(0, 0%, 99%)",
  },
};

const keyPrefix = /^(Key|Digit)/;

/** sonner's `hotkey` (`["altKey", "KeyT"]`) as a UI SDK shortcut (`"alt+t"`). */
const shortcutOf = (hotkey: string[]) =>
  hotkey
    .map((key) => {
      if (key.endsWith("Key") && key !== "Key") {
        return key.slice(0, -3).toLowerCase();
      }
      return key.replace(keyPrefix, "").toLowerCase();
    })
    .join("+");

export interface ToasterProps {
  className?: string;
  /**
   * Shows a close button on every toast.
   *
   * @default false
   */
  closeButton?: boolean;
  /**
   * Where the toasts render: the docs preview, else the body, by default;
   * `null` renders them in place.
   */
  container?: React.ComponentProps<typeof ToastRegion>["container"];
  /**
   * The region's accessible name.
   *
   * @default "Notifications"
   */
  containerAriaLabel?: string;
  /** Replaces the region's accessible name, like `containerAriaLabel`. */
  customAriaLabel?: string;
  /** The writing direction: the page's when unset. */
  dir?: "rtl" | "ltr" | "auto";
  /**
   * How long toasts show, in ms, unless one says otherwise.
   *
   * @default 4000
   */
  duration?: number;
  /**
   * Keeps the stack expanded, not only while hovered or focused.
   *
   * @default false
   */
  expand?: boolean;
  /**
   * The space between expanded toasts, in px.
   *
   * @default 14
   */
  gap?: number;
  /**
   * The keys that move focus to the toasts and back.
   *
   * @default ["altKey", "KeyT"]
   */
  hotkey?: string[];
  /** Replaces this file's icons, one type at a time. */
  icons?: ToastIcons;
  invert?: boolean;
  /** Mobile screens' distance from the edges. */
  mobileOffset?: Offset;
  /** The distance from the edges of the screen. */
  offset?: Offset;
  /**
   * Where toasts show, unless one says otherwise.
   *
   * @default "bottom-right"
   */
  position?: Position;
  richColors?: boolean;
  style?: React.CSSProperties;
  /** `light` or `dark`: the page's theme when unset. */
  theme?: Theme;
  /** Defaults for every toast. */
  toastOptions?: {
    actionButtonStyle?: React.CSSProperties;
    cancelButtonStyle?: React.CSSProperties;
    className?: string;
    classNames?: ToastClassnames;
    closeButton?: boolean;
    closeButtonAriaLabel?: string;
    descriptionClassName?: string;
    duration?: number;
    style?: React.CSSProperties;
    unstyled?: boolean;
  };
  /**
   * How many toasts show at once; the rest wait their turn.
   *
   * @default 3
   */
  visibleToasts?: number;
}

const defaultIcons: ToastIcons = {
  error: <OctagonXIcon aria-hidden="true" className="size-4" />,
  info: <InfoIcon aria-hidden="true" className="size-4" />,
  loading: (
    <Loader2Icon
      aria-hidden="true"
      className="size-4 animate-spin motion-reduce:animate-none"
    />
  ),
  success: <CircleCheckIcon aria-hidden="true" className="size-4" />,
  warning: <TriangleAlertIcon aria-hidden="true" className="size-4" />,
};

interface ItemProps {
  closeButton?: boolean;
  icons: ToastIcons;
  invert?: boolean;
  item: ToastData<React.ReactNode>;
  richColors?: boolean;
  theme: "light" | "dark";
  toastOptions: NonNullable<ToasterProps["toastOptions"]>;
}

/** What a toast's parts share: its record, whether it wears sonner's look, and its class names. */
interface PartsProps {
  classes: ToastClassnames;
  record: ToastT;
  richColors?: boolean;
  styled: boolean;
  theme: "light" | "dark";
}

const slots = [
  "actionButton",
  "cancelButton",
  "closeButton",
  "content",
  "description",
  "icon",
  "title",
  "toast",
] as const;

/** The Toaster's class names for each part, then the toast's own. */
const mergeClasses = (
  shared: ToastClassnames = {},
  own: ToastClassnames = {}
): ToastClassnames =>
  Object.fromEntries(slots.map((slot) => [slot, cn(shared[slot], own[slot])]));

const richColorClasses =
  "data-[type=error]:border-(--error-border) data-[type=info]:border-(--info-border) data-[type=success]:border-(--success-border) data-[type=warning]:border-(--warning-border) data-[type=error]:bg-(--error-bg) data-[type=info]:bg-(--info-bg) data-[type=success]:bg-(--success-bg) data-[type=warning]:bg-(--warning-bg) data-[type=error]:text-(--error-text) data-[type=info]:text-(--info-text) data-[type=success]:text-(--success-text) data-[type=warning]:text-(--warning-text)";

const richColorCloseClasses =
  "in-data-[type=error]:border-(--error-border) in-data-[type=info]:border-(--info-border) in-data-[type=success]:border-(--success-border) in-data-[type=warning]:border-(--warning-border) in-data-[type=error]:bg-(--error-bg) in-data-[type=info]:bg-(--info-bg) in-data-[type=success]:bg-(--success-bg) in-data-[type=warning]:bg-(--warning-bg) in-data-[type=error]:text-(--error-text) in-data-[type=info]:text-(--info-text) in-data-[type=success]:text-(--success-text) in-data-[type=warning]:text-(--warning-text)";

const toastClasses = [
  "rounded-2xl pointer-events-auto absolute inset-x-0 box-border h-(--toast-height) select-none outline-none [overflow-wrap:anywhere] max-[600px]:w-full",
  "z-[calc(100-var(--toast-index))] [transition:transform_400ms,opacity_400ms,height_400ms,box-shadow_200ms]",
  // The stack: collapsed toasts peek out by `--gap` and shrink, expanded ones line up.
  "[--sign:-1] group-data-[side=top]/toaster:top-0 group-data-[side=bottom]/toaster:bottom-0 group-data-[side=top]/toaster:[--sign:1]",
  "[--y:0px] [transform:translateY(calc(var(--y)+var(--toast-swipe-y,0px)+var(--out-y,0px)))_translateX(calc(var(--toast-swipe-x,0px)+var(--out-x,0px)))_scale(var(--scale,1))]",
  "not-data-front:not-data-expanded:h-(--toast-front-height) not-data-front:not-data-expanded:[--scale:calc(1-var(--toast-index)*0.05)] not-data-front:not-data-expanded:[--y:calc(var(--sign)*var(--gap)*var(--toast-index))]",
  "data-expanded:[--y:calc(var(--sign)*(var(--toast-offset,0px)+var(--toast-index)*var(--gap)))]",
  "data-expanded:after:absolute data-expanded:after:inset-x-0 data-expanded:after:h-[calc(var(--gap)+1px)] data-expanded:after:content-[''] group-data-[side=top]/toaster:data-expanded:after:top-full group-data-[side=bottom]/toaster:data-expanded:after:bottom-full",
  "data-starting-style:opacity-0 data-starting-style:[--y:calc(var(--sign)*-100%)]",
  "data-ending-style:opacity-0 data-front:data-ending-style:not-data-swipe-direction:[--y:calc(var(--sign)*-100%)]",
  "not-data-front:data-expanded:data-ending-style:[--y:calc(var(--sign)*(var(--toast-offset,0px)+var(--toast-index)*var(--gap))-var(--sign)*100%)]",
  "not-data-front:not-data-expanded:data-ending-style:[--y:40%] not-data-front:not-data-expanded:data-ending-style:[transition:transform_500ms,opacity_200ms]",
  "data-swipe-direction:[transition:transform_200ms_ease-out,opacity_200ms_ease-out] data-swiping:[transition:none]",
  "data-[swipe-direction=down]:[--out-y:100%] data-[swipe-direction=left]:[--out-x:-100%] data-[swipe-direction=right]:[--out-x:100%] data-[swipe-direction=up]:[--out-y:-100%]",
  "motion-reduce:transition-none! motion-reduce:*:transition-none!",
];

const styledToastClasses = [
  "flex w-(--width) items-center gap-1.5 rounded-(--border-radius) border border-(--normal-border) bg-(--normal-bg) p-4 text-(--normal-text) text-[13px] shadow-[0_4px_12px_rgba(0,0,0,0.1)] focus-visible:shadow-[0_4px_12px_rgba(0,0,0,0.1),0_0_0_2px_rgba(0,0,0,0.2)]",
  "not-data-front:not-data-expanded:*:opacity-0 *:transition-opacity *:duration-400",
];

const buttonClass =
  "ms-auto flex h-6 shrink-0 cursor-pointer items-center rounded-[4px] border-none bg-(--normal-text) px-2 font-medium text-(--normal-bg) text-[12px] outline-none transition-[opacity,box-shadow] duration-400 focus-visible:shadow-[0_0_0_2px_rgba(0,0,0,0.4)]";

const SonnerClose = (
  props: PartsProps & { icon?: React.ReactNode; label?: string }
) => {
  const { classes, record, richColors, theme, icon, label } = props;

  return (
    <ToastClose
      aria-label={label ?? "Close toast"}
      className={cn(
        "absolute start-0 top-0 z-1 flex size-5 -translate-x-[35%] -translate-y-[35%] cursor-pointer items-center justify-center rounded-full border border-(--normal-border) bg-(--normal-bg) p-0 text-(--normal-text) transition-[opacity,background,border-color] focus-visible:shadow-[0_4px_12px_rgba(0,0,0,0.1),0_0_0_2px_rgba(0,0,0,0.2)] data-disabled:cursor-not-allowed rtl:translate-x-[35%] [&_svg]:size-3",
        theme === "dark"
          ? "hover:border-[hsl(0,0%,25%)] hover:bg-[hsl(0,0%,12%)]"
          : "hover:border-[hsl(0,0%,90.9%)] hover:bg-[hsl(0,0%,97.3%)]",
        richColors && richColorCloseClasses,
        classes.closeButton
      )}
      data-disabled={record.dismissible === false || undefined}
    >
      {icon ?? <XIcon aria-hidden="true" />}
    </ToastClose>
  );
};

const SonnerBody = (
  props: PartsProps & { descriptionClassName?: string; icon: React.ReactNode }
) => {
  const { classes, record, richColors, styled, descriptionClassName, icon } =
    props;
  const description = show(record.description);
  let descriptionColor = "text-inherit";
  if (!richColors) {
    descriptionColor =
      "text-[#3f3f3f] group-data-[theme=dark]/toaster:text-[#e8e8e8]";
  }

  return (
    <>
      {icon ? (
        <div
          className={cn(
            styled &&
              "relative ms-[-3px] me-1 flex size-4 shrink-0 items-center justify-start *:shrink-0 [&_svg]:ms-[-1px]",
            classes.icon
          )}
          data-icon=""
        >
          {icon}
        </div>
      ) : null}
      <div
        className={cn(
          styled && "flex min-w-0 flex-1 flex-col gap-0.5",
          classes.content
        )}
        data-content=""
      >
        <ToastTitle
          className={cn(
            styled && "font-medium text-inherit leading-normal",
            classes.title
          )}
          data-title=""
        >
          {record.jsx ?? show(record.title)}
        </ToastTitle>
        {description ? (
          <ToastDescription
            className={cn(
              styled && [descriptionColor, "font-normal leading-[1.4]"],
              descriptionClassName,
              record.descriptionClassName,
              classes.description
            )}
            data-description=""
          >
            {description}
          </ToastDescription>
        ) : null}
      </div>
    </>
  );
};

const SonnerButtons = (
  props: PartsProps & {
    actionStyle?: React.CSSProperties;
    cancelStyle?: React.CSSProperties;
  }
) => {
  const { classes, record, styled, actionStyle, cancelStyle } = props;
  const { action, cancel } = record;
  const key = String(record.id);

  return (
    <>
      {React.isValidElement(cancel) ? cancel : null}
      {isAction(cancel) ? (
        <ToastClose
          className={cn(
            styled && [
              buttonClass,
              "bg-black/8 text-(--normal-text) group-data-[theme=dark]/toaster:bg-white/30",
            ],
            classes.cancelButton
          )}
          data-button=""
          data-cancel=""
          // Runs before the part closes the toast, which a toast that can't be dismissed skips.
          onClick={(event) => {
            if (record.dismissible === false) {
              return;
            }
            canceled.add(key);
            cancel.onClick(event);
            if (event.defaultPrevented) {
              canceled.delete(key);
            }
          }}
          style={record.cancelButtonStyle ?? cancelStyle}
        >
          {cancel.label}
        </ToastClose>
      ) : null}
      {React.isValidElement(action) ? action : null}
      {isAction(action) ? (
        <ToastAction
          className={cn(styled && buttonClass, classes.actionButton)}
          data-action=""
          data-button=""
          // Runs first: `preventDefault()` keeps the toast open, as in sonner.
          onClick={(event) => action.onClick(event)}
          style={
            action.actionButtonStyle ?? record.actionButtonStyle ?? actionStyle
          }
        >
          {action.label}
        </ToastAction>
      ) : null}
    </>
  );
};

/** The toasts a region has shown. */
const shownToasts = new Set<string>();

/**
 * Keeps a toast's entrance to its first showing: a Toaster taking over a
 * position shows the toasts already up where they are.
 */
const useEntrance = (key: string) => {
  const [resumed] = React.useState(() => shownToasts.has(key));
  const el = React.useRef<HTMLLIElement | null>(null);

  React.useLayoutEffect(() => {
    shownToasts.add(key);
    // UI SDK marks a toast's first frame `data-starting-style` as it binds,
    // and measures it, so the transition back from it is finished at once.
    const node = el.current;
    if (resumed && node?.hasAttribute("data-starting-style")) {
      node.removeAttribute("data-starting-style");
      for (const animation of node.getAnimations()) {
        if ("transitionProperty" in animation) {
          animation.finish();
        }
      }
    }
    return () => {
      if (!find(key)) {
        shownToasts.delete(key);
      }
    };
  }, [key, resumed]);

  return el;
};

const SonnerToast = (props: ItemProps) => {
  const { item, icons, theme, toastOptions } = props;
  const entrance = useEntrance(item.id);
  const record = item.data as ToastT;
  const type = record.type ?? "default";
  const typeKey = queueType(type);
  const styled = !(record.jsx || record.unstyled || toastOptions.unstyled);
  const richColors = record.richColors ?? props.richColors;
  const invert = record.invert ?? props.invert;
  const closeButton = record.closeButton ?? props.closeButton;
  const classes = mergeClasses(toastOptions.classNames, record.classNames);
  const parts = { classes, record, richColors, styled, theme };
  let icon: React.ReactNode = null;
  if (record.icon !== null) {
    icon = record.icon ?? icons[typeKey as keyof ToastIcons] ?? null;
  }

  return (
    <ToastPrimitive
      className={cn(
        toastClasses,
        styled && styledToastClasses,
        styled && richColors && richColorClasses,
        toastOptions.className,
        record.className,
        classes.toast,
        toastOptions.classNames?.[typeKey],
        record.classNames?.[typeKey]
      )}
      data-testid={record.testId}
      ref={entrance}
      style={{
        ...(invert ? invertVariables[theme] : undefined),
        ...toastOptions.style,
        ...record.style,
      }}
    >
      {closeButton && !record.jsx && type !== "loading" ? (
        <SonnerClose
          {...parts}
          icon={icons.close}
          label={toastOptions.closeButtonAriaLabel}
        />
      ) : null}
      <SonnerBody
        {...parts}
        descriptionClassName={toastOptions.descriptionClassName}
        icon={icon}
      />
      <SonnerButtons
        {...parts}
        actionStyle={toastOptions.actionButtonStyle}
        cancelStyle={toastOptions.cancelButtonStyle}
      />
    </ToastPrimitive>
  );
};

export const Toaster = (props: ToasterProps) => {
  const {
    className,
    closeButton,
    container,
    containerAriaLabel = "Notifications",
    customAriaLabel,
    dir,
    duration,
    expand = false,
    gap = 14,
    hotkey = ["altKey", "KeyT"],
    icons,
    invert,
    mobileOffset,
    offset,
    position = "bottom-right",
    richColors,
    style,
    theme,
    toastOptions = {},
    visibleToasts = 3,
  } = props;
  // Follows the page's theme, not only the system's: a dark page in a light
  // system would otherwise get light toasts with unreadable text.
  const pageTheme = React.useSyncExternalStore(
    watchPageTheme,
    readPageTheme,
    readServerTheme
  );
  const pageDirection = React.useSyncExternalStore(
    watchDirection,
    readDirection,
    readServerDirection
  );
  const previewNode = usePreviewPortal();
  const { page, regions } = useRegions(
    { duration: toastOptions.duration ?? duration, position },
    container === undefined ? (previewNode ?? PAGE) : container
  );
  const popup = usePopupContainer(
    page && container === undefined ? document.body : container
  );
  const resolvedTheme = theme && theme !== "system" ? theme : pageTheme;
  const direction = dir === "rtl" || dir === "ltr" ? dir : pageDirection;
  const mergedIcons = { ...defaultIcons, ...icons };
  const options = {
    ...toastOptions,
    closeButton: closeButton ?? toastOptions.closeButton,
  };

  // `style` is merged into these, so passing it keeps the theme's colors.
  const regionStyle: Record<string, unknown> = {
    "--border-radius": "var(--radius)",
    "--gap": `${gap}px`,
    "--normal-bg": "var(--popover)",
    "--normal-border": "var(--border)",
    "--normal-text": "var(--popover-foreground)",
    "--width": "356px",
    ...offsetVariables(offset, mobileOffset),
    ...themeVariables[resolvedTheme],
    ...style,
  };

  return popup.withSource(
    regions.map((place) => {
      const [y, x] = place.split("-") as ["top" | "bottom", string];
      let align: "start" | "center" | "end" = "center";
      if (x !== "center") {
        align = (x === "left") === (direction === "ltr") ? "start" : "end";
      }

      return (
        <ToastRegion
          align={align}
          aria-label={customAriaLabel ?? containerAriaLabel}
          className={cn(
            "toaster group group/toaster pointer-events-none fixed m-0 box-border w-(--width) list-none p-0 outline-none",
            "[font-family:ui-sans-serif,system-ui,-apple-system,BlinkMacSystemFont,'Segoe_UI',Roboto,'Helvetica_Neue',Arial,'Noto_Sans',sans-serif,'Apple_Color_Emoji','Segoe_UI_Emoji','Segoe_UI_Symbol','Noto_Color_Emoji']",
            y === "top"
              ? "top-(--offset-top) max-[600px]:top-(--mobile-offset-top)"
              : "bottom-(--offset-bottom) max-[600px]:bottom-(--mobile-offset-bottom)",
            x === "left" && "left-(--offset-left)",
            x === "right" && "right-(--offset-right)",
            x === "center" && "left-1/2 -translate-x-1/2",
            "max-[600px]:right-(--mobile-offset-right) max-[600px]:left-(--mobile-offset-left) max-[600px]:w-auto max-[600px]:translate-x-0",
            className
          )}
          container={popup.container}
          data-theme={resolvedTheme}
          dir={dir === "auto" ? undefined : dir}
          expanded={expand}
          key={place}
          maxVisible={visibleToasts}
          shortcut={hotkey.length ? shortcutOf(hotkey) : null}
          side={y}
          style={regionStyle as React.CSSProperties}
          toaster={queueAt(place)}
        >
          {(_toast, item) => (
            <SonnerToast
              closeButton={options.closeButton}
              icons={mergedIcons}
              invert={invert}
              item={item.toast}
              richColors={richColors}
              theme={resolvedTheme}
              toastOptions={options}
            />
          )}
        </ToastRegion>
      );
    })
  );
};
