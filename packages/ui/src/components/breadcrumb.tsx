import { type RenderProp, renderElement } from "@ui-sdk/react/primitive";
import { ChevronRightIcon, MoreHorizontalIcon } from "lucide-react";
import type React from "react";
import { cn } from "@hardness/ui/lib/utils";

export const Breadcrumb = (props: React.ComponentProps<"nav">) => {
  const { className, ...rest } = props;

  return (
    <nav
      aria-label="breadcrumb"
      className={cn("", className)}
      data-slot="breadcrumb"
      {...rest}
    />
  );
};

export const BreadcrumbList = (props: React.ComponentProps<"ol">) => {
  const { className, ...rest } = props;

  return (
    <ol
      className={cn(
        "text-muted-foreground gap-1.5 text-sm wrap-break-word flex flex-wrap items-center",
        className
      )}
      data-slot="breadcrumb-list"
      {...rest}
    />
  );
};

export const BreadcrumbItem = (props: React.ComponentProps<"li">) => {
  const { className, ...rest } = props;

  return (
    <li
      className={cn("gap-1 inline-flex items-center", className)}
      data-slot="breadcrumb-item"
      {...rest}
    />
  );
};

export interface BreadcrumbLinkState {
  slot: "breadcrumb-link";
}

export type BreadcrumbLinkProps = React.ComponentProps<"a"> & {
  /** Renders your own element, like a router's link, with the link's props. */
  render?: RenderProp<BreadcrumbLinkState>;
};

export const BreadcrumbLink = (props: BreadcrumbLinkProps) => {
  const { className, render, ...rest } = props;

  return renderElement(
    "a",
    {
      "data-slot": "breadcrumb-link",
      ...rest,
      className: cn("hover:text-foreground transition-colors", className),
    },
    render,
    { slot: "breadcrumb-link" }
  );
};

export const BreadcrumbPage = (props: React.ComponentProps<"span">) => {
  const { className, ...rest } = props;

  return (
    // biome-ignore lint/a11y/useFocusableInteractive: Current page is not a navigable control.
    // biome-ignore lint/a11y/useSemanticElements: Breadcrumb current page uses role=link.
    <span
      aria-current="page"
      aria-disabled="true"
      className={cn("text-foreground font-normal", className)}
      data-slot="breadcrumb-page"
      role="link"
      {...rest}
    />
  );
};

export const BreadcrumbSeparator = (props: React.ComponentProps<"li">) => {
  const { children, className, ...rest } = props;

  return (
    <li
      aria-hidden="true"
      className={cn("[&>svg]:size-3.5", className)}
      data-slot="breadcrumb-separator"
      role="presentation"
      {...rest}
    >
      {children ?? <ChevronRightIcon className="rtl:rotate-180" />}
    </li>
  );
};

export const BreadcrumbEllipsis = (props: React.ComponentProps<"span">) => {
  const { className, ...rest } = props;

  return (
    <span
      aria-hidden="true"
      className={cn(
        "size-5 [&>svg]:size-4 flex items-center justify-center",
        className
      )}
      data-slot="breadcrumb-ellipsis"
      role="presentation"
      {...rest}
    >
      <MoreHorizontalIcon />
      <span className="sr-only">More</span>
    </span>
  );
};
