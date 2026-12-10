"use client";

import {
  FieldDescription as FieldDescriptionPrimitive,
  FieldError as FieldErrorPrimitive,
  FieldLabel as FieldLabelPrimitive,
  FieldLegend as FieldLegendPrimitive,
  Field as FieldPrimitive,
  FieldSet as FieldSetPrimitive,
  type FieldState,
} from "@ui-sdk/react/field";
import { type RenderProp, renderElement } from "@ui-sdk/react/primitive";
import type React from "react";
import { createContext, useContext, useEffect, useMemo, useRef } from "react";
import { tv, type VariantProps } from "tailwind-variants";
import { cn } from "@hardness/ui/lib/utils";
import { Separator } from "@hardness/ui/components/separator";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

export const FieldSet = (
  props: WithClassName<React.ComponentProps<typeof FieldSetPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <FieldSetPrimitive
      className={cn("gap-4 has-[>[data-slot=checkbox-group]]:gap-3 has-[>[data-slot=radio-group]]:gap-3 flex flex-col", className)}
      {...rest}
    />
  );
};

export const FieldLegend = (
  props: WithClassName<React.ComponentProps<typeof FieldLegendPrimitive>> & {
    variant?: "legend" | "label";
  }
) => {
  const { className, variant = "legend", ...rest } = props;

  return (
    <FieldLegendPrimitive
      className={cn("mb-1.5 font-medium data-[variant=label]:text-sm data-[variant=legend]:text-base", className)}
      data-variant={variant}
      {...rest}
    />
  );
};

// A plain `<div>`, as UI SDK's FieldGroup is, so an author's `data-slot`
// (`checkbox-group`, which the skins space tighter) still lands.
export const FieldGroup = (props: React.ComponentProps<"div">) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn(
        "gap-5 data-[slot=checkbox-group]:gap-3 *:data-[slot=field-group]:gap-4 group/field-group @container/field-group flex w-full flex-col",
        className
      )}
      data-slot="field-group"
      {...rest}
    />
  );
};

const fieldVariants = tv({
  // UI SDK marks an invalid field with a bare `data-invalid`, where the skins
  // read `data-invalid="true"`.
  base: "data-[invalid=true]:text-destructive gap-2 group/field flex w-full data-invalid:text-destructive",
  defaultVariants: {
    orientation: "vertical",
  },
  variants: {
    /**
     * Stacks the label over the control (`vertical`), puts them side by side
     * (`horizontal`), or side by side on wide containers only (`responsive`).
     * The widths skip a popup rendered in place (`[popover]`), which sizes itself.
     */
    orientation: {
      horizontal:
        "cn-field-orientation-horizontal flex-row items-center has-[>[data-slot=field-content]]:items-start *:data-[slot=field-label]:flex-auto has-[>[data-slot=field-content]]:[&>[role=checkbox],[role=radio]]:mt-px",
      responsive:
        "cn-field-orientation-responsive @md/field-group:flex-row flex-col @md/field-group:items-center @md/field-group:has-[>[data-slot=field-content]]:items-start @md/field-group:*:data-[slot=field-label]:flex-auto *:[&:where(:not([popover]))]:w-full @md/field-group:*:[&:where(:not([popover]))]:w-auto [&>.sr-only]:w-auto @md/field-group:has-[>[data-slot=field-content]]:[&>[role=checkbox],[role=radio]]:mt-px",
      vertical:
        "cn-field-orientation-vertical flex-col *:[&:where(:not([popover]))]:w-full [&>.sr-only]:w-auto",
    },
  },
});

/**
 * Whether a part sits inside a `FieldLabel`, as a choice card's `Field` does:
 * there the field is only layout, and a `group` role would keep the card's
 * text out of its control's name.
 */
const InsideLabelContext = createContext(false);

/** Whether a part sits inside a `Field`, which announces its errors itself. */
const InsideFieldContext = createContext(false);

/**
 * The native controls a field may hold beside the one UI SDK wires. Hidden
 * ones are a control's form field, like the `<textarea>` a Select submits.
 */
const NATIVE_CONTROLS =
  ':is(input:not([type="hidden"]), select, textarea):not([aria-hidden="true"])';
/** What the field added to a control, so it replaces only that. */
const ADDED = {
  describedBy: "data-field-describedby",
  invalid: "data-field-invalid",
  labelledBy: "data-field-labelledby",
} as const;

const SPACES = /\s+/;

const tokens = (value: string | null) =>
  value ? value.split(SPACES).filter(Boolean) : [];

const setOrRemove = (el: Element, name: string, value: string) => {
  if (value) {
    el.setAttribute(name, value);
  } else {
    el.removeAttribute(name);
  }
};

/**
 * Puts `want` in an id list, drops the ids it added before that it no longer
 * wants, and keeps everything else where it is. It writes only what's missing
 * or stale, so UI SDK writing the same list never fights it.
 */
const syncIds = (el: Element, name: string, mark: string, want: string[]) => {
  const before = tokens(el.getAttribute(mark));
  const current = tokens(el.getAttribute(name));
  const kept = [
    ...new Set(
      current.filter((id) => want.includes(id) || !before.includes(id))
    ),
  ];
  const next = [...kept, ...want.filter((id) => !kept.includes(id))];
  if (next.join(" ") !== current.join(" ")) {
    setOrRemove(el, name, next.join(" "));
  }
  if (want.join(" ") !== before.join(" ")) {
    setOrRemove(el, mark, want.join(" "));
  }
};

/**
 * UI SDK wires one control to a field's label, description and errors. This
 * reaches the native inputs, selects and textareas it leaves out, as the
 * other bases' fields describe every control they hold: each is described by
 * the field's descriptions and showing errors, invalid with the field, and
 * named by its label when it has no name of its own. Controls of a nested
 * field, and those inside a control UI SDK wired, are left alone.
 */
const linkControls = (field: HTMLElement) => {
  const own = (el: Element) => el.closest('[data-slot="field"]') === field;
  const idsOf = (slot: string) =>
    [...field.querySelectorAll(`[data-slot="${slot}"][id]`)]
      .filter(own)
      .map((el) => el.id);
  const labels = idsOf("field-label");
  const described = [...idsOf("field-description"), ...idsOf("field-error")];
  const parts = new Set([...labels, ...described]);
  const invalid = field.hasAttribute("data-invalid");

  // Pointing at the field's parts with ids the field didn't add here means
  // UI SDK (or the author) wired it.
  const wired = (el: Element) => {
    const added = [
      ...tokens(el.getAttribute(ADDED.describedBy)),
      ...tokens(el.getAttribute(ADDED.labelledBy)),
    ];
    return [
      ...tokens(el.getAttribute("aria-describedby")),
      ...tokens(el.getAttribute("aria-labelledby")),
    ].some((id) => parts.has(id) && !added.includes(id));
  };
  const insideWired = (control: Element) => {
    for (
      let node: Element | null = control;
      node && node !== field;
      node = node.parentElement
    ) {
      if (wired(node)) {
        return true;
      }
    }
    return false;
  };

  for (const control of field.querySelectorAll<HTMLElement>(NATIVE_CONTROLS)) {
    if (!own(control)) {
      continue;
    }
    const linked = !insideWired(control);
    syncIds(
      control,
      "aria-describedby",
      ADDED.describedBy,
      linked ? described : []
    );
    const addedLabels = tokens(control.getAttribute(ADDED.labelledBy));
    const named =
      control.hasAttribute("aria-label") ||
      tokens(control.getAttribute("aria-labelledby")).some(
        (id) => !addedLabels.includes(id)
      ) ||
      ((control as HTMLInputElement).labels?.length ?? 0) > 0;
    syncIds(
      control,
      "aria-labelledby",
      ADDED.labelledBy,
      linked && !named ? labels : []
    );
    const markedInvalid = control.hasAttribute(ADDED.invalid);
    if (linked && invalid && !control.hasAttribute("aria-invalid")) {
      control.setAttribute("aria-invalid", "true");
      control.setAttribute(ADDED.invalid, "");
    } else if (markedInvalid && !(linked && invalid)) {
      control.removeAttribute("aria-invalid");
      control.removeAttribute(ADDED.invalid);
    }
  }
};

/** Keeps a field's native controls linked as controls, parts and ids change. */
const useLinkedControls = () => {
  const root = useRef<HTMLElement | null>(null);

  useEffect(() => {
    const field = root.current;
    if (!field) {
      return;
    }
    // A task later, once UI SDK has wired its control in its microtasks.
    let timer: ReturnType<typeof setTimeout> | undefined;
    const schedule = () => {
      clearTimeout(timer);
      timer = setTimeout(() => linkControls(field));
    };
    schedule();
    const observer = new MutationObserver(schedule);
    observer.observe(field, {
      attributeFilter: [
        "aria-describedby",
        "aria-hidden",
        "aria-label",
        "aria-labelledby",
        "data-invalid",
        "id",
      ],
      childList: true,
      subtree: true,
    });
    return () => {
      clearTimeout(timer);
      observer.disconnect();
    };
  }, []);

  return root;
};

export interface FieldProps
  extends WithClassName<React.ComponentProps<typeof FieldPrimitive>>,
    VariantProps<typeof fieldVariants> {
  /**
   * Marks the field invalid, as a form library reports it: the field turns
   * destructive and its control gets `aria-invalid`. Leave it out (or
   * `false`) and the browser's own validation shows after a submit.
   */
  invalid?: boolean;
}

export const Field = (props: FieldProps) => {
  const {
    className,
    invalid,
    disabled,
    orientation = "vertical",
    ref,
    ...rest
  } = props;
  const insideLabel = useContext(InsideLabelContext);
  const root = useLinkedControls();
  const setRef = (el: HTMLDivElement | null) => {
    root.current = el;
    if (typeof ref === "function") {
      ref(el);
    } else if (ref) {
      ref.current = el;
    }
  };
  // The other bases mark a disabled field by hand with `data-disabled`; UI SDK
  // writes that attribute itself, so it becomes the field's own `disabled`.
  const marked = (rest as { "data-disabled"?: unknown })["data-disabled"];
  const markedDisabled =
    marked !== undefined && marked !== false && marked !== "false";

  return (
    <InsideFieldContext.Provider value={true}>
      <FieldPrimitive
        className={cn(fieldVariants({ orientation }), className)}
        data-orientation={orientation}
        disabled={disabled ?? (markedDisabled || undefined)}
        // `false` would hide the browser's validation too; Base UI's leaves it.
        invalid={invalid ? true : undefined}
        ref={setRef}
        role={insideLabel ? undefined : "group"}
        {...rest}
      />
    </InsideFieldContext.Provider>
  );
};

export const FieldContent = (props: React.ComponentProps<"div">) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn(
        "gap-0.5 group/field-content flex flex-1 flex-col leading-snug",
        className
      )}
      data-slot="field-content"
      {...rest}
    />
  );
};

/**
 * A label pointed at its control's id by hand. UI SDK's label points at the
 * control only once it mounts, so a control with an id of its own would get a
 * label for another id in the server's HTML.
 */
const labelFor =
  (htmlFor: string, render: RenderProp<FieldState> | undefined) =>
  (props: Record<string, unknown>, state: FieldState) =>
    renderElement("label", { ...props, htmlFor }, render, state);

export const FieldLabel = (
  props: WithClassName<React.ComponentProps<typeof FieldLabelPrimitive>>
) => {
  const { className, htmlFor, render, ...rest } = props;

  return (
    <InsideLabelContext.Provider value={true}>
      <FieldLabelPrimitive
        className={cn(
          "gap-2 text-sm leading-none font-medium group-data-[disabled=true]:opacity-50 peer-disabled:opacity-50 flex select-none items-center peer-disabled:cursor-not-allowed group-data-[disabled=true]:pointer-events-none",
          "has-data-checked:bg-primary/5 has-data-checked:border-primary/30 dark:has-data-checked:border-primary/20 dark:has-data-checked:bg-primary/10 gap-2 leading-snug group-data-[disabled=true]/field:opacity-50 has-[>[data-slot=field]]:rounded-lg has-[>[data-slot=field]]:border has-[>[data-slot=field]]:not-has-[:disabled,[data-disabled]]:hover:bg-muted/50 has-[>[data-slot=field]]:has-[:focus-visible]:border-ring has-[>[data-slot=field]]:has-[:focus-visible]:ring-ring/50 has-[>[data-slot=field]]:has-[:focus-visible]:ring-3 *:data-[slot=field]:p-2.5 group/field-label peer/field-label flex w-fit",
          "has-[>[data-slot=field]]:w-full has-[>[data-slot=field]]:flex-col",
          // UI SDK's bare `data-disabled`, where the skins read `="true"`.
          "group-data-disabled/field:pointer-events-none group-data-disabled/field:opacity-50",
          className
        )}
        render={htmlFor ? labelFor(htmlFor, render) : render}
        {...rest}
      />
    </InsideLabelContext.Provider>
  );
};

export const FieldTitle = (props: React.ComponentProps<"div">) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn(
        "gap-2 leading-snug text-sm font-medium group-data-[disabled=true]/field:opacity-50 flex w-fit items-center group-data-disabled/field:opacity-50",
        className
      )}
      data-slot="field-label"
      {...rest}
    />
  );
};

export const FieldDescription = (
  props: WithClassName<React.ComponentProps<typeof FieldDescriptionPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    // Inside a Field it describes the control; right inside a FieldSet, the set.
    <FieldDescriptionPrimitive
      className={cn(
        "text-muted-foreground text-start text-sm [[data-variant=legend]+&]:-mt-1.5 font-normal leading-normal group-has-data-horizontal/field:text-balance",
        "nth-last-2:-mt-1 last:mt-0",
        "[&>a:hover]:text-primary [&>a]:underline [&>a]:underline-offset-4",
        className
      )}
      {...rest}
    />
  );
};

export const FieldSeparator = (
  props: React.ComponentProps<"div"> & {
    children?: React.ReactNode;
  }
) => {
  const { children, className, ...rest } = props;

  return (
    <div
      className={cn("-my-2 h-5 text-sm group-data-[variant=outline]/field-group:-mb-2 relative", className)}
      data-content={!!children}
      data-slot="field-separator"
      {...rest}
    >
      <Separator className="absolute inset-0 top-1/2" />
      {children ? (
        <span
          className="text-muted-foreground px-2 relative mx-auto block w-fit bg-background"
          data-slot="field-separator-content"
        >
          {children}
        </span>
      ) : null}
    </div>
  );
};

type FieldErrorPrimitiveProps = React.ComponentProps<
  typeof FieldErrorPrimitive
>;

export const FieldError = (
  props: WithClassName<FieldErrorPrimitiveProps> & {
    /**
     * Errors to show, such as a form library's (`{ message }` each): one as
     * text, several as a list, repeats once.
     */
    errors?: Array<{ message?: string } | undefined>;
  }
) => {
  const { className, children, errors, match, ...rest } = props;
  const insideField = useContext(InsideFieldContext);

  const content = useMemo(() => {
    if (children) {
      return children;
    }

    if (!errors?.length) {
      return null;
    }

    const uniqueErrors = [
      ...new Map(errors.map((error) => [error?.message, error])).values(),
    ];

    if (uniqueErrors.length === 1) {
      return uniqueErrors[0]?.message;
    }

    return (
      <ul className="ms-4 flex list-disc flex-col gap-1">
        {uniqueErrors.map(
          (error) =>
            error?.message && <li key={error.message}>{error.message}</li>
        )}
      </ul>
    );
  }, [children, errors]);

  return (
    // Text of its own shows whenever it's given, as the other bases' errors
    // do. With none, UI SDK shows the browser's message once a submit finds
    // the field invalid. In a Field, UI SDK announces an error that appears
    // while the person stays put, so only one outside a Field is an alert.
    <FieldErrorPrimitive
      className={cn("text-destructive text-sm font-normal", className)}
      match={match ?? (content ? true : undefined)}
      role={insideField ? undefined : "alert"}
      {...rest}
    >
      {content || undefined}
    </FieldErrorPrimitive>
  );
};
