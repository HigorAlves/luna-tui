import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import type { ReactElement } from "react"
import { configure, render } from "@testing-library/react"

/** jsdom has no Web Animations, and hides a top-layer popover or dialog from role queries. */
if (!Element.prototype.getAnimations) Element.prototype.getAnimations = () => []
if (!HTMLElement.prototype.scrollIntoView) HTMLElement.prototype.scrollIntoView = () => {}

// ...nor CSS.supports, which the dialog's scroll lock calls.
if (typeof CSS === "undefined" || !CSS.supports) {
  Object.defineProperty(globalThis, "CSS", {
    value: { ...(globalThis as { CSS?: object }).CSS, supports: () => false, escape: (s: string) => s },
    configurable: true,
  })
}

// jsdom does not know the top layer, so a popover or dialog reads as hidden: let role queries see it.
configure({ defaultHidden: true })

export const HIDDEN = { hidden: true } as const

export function renderWithQuery(ui: ReactElement, seed?: (client: QueryClient) => void) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  seed?.(client)
  return { client, ...render(<QueryClientProvider client={client}>{ui}</QueryClientProvider>) }
}
