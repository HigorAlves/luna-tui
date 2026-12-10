import { QueryClient, QueryClientProvider } from "@tanstack/react-query"
import type { ReactNode } from "react"
import { boardKeys } from "../../../hooks/use-board"
import { MOCK_BOARD } from "../../../services/mock-data"
import type { Task } from "../../../types"

// jsdom has no CSS.supports, which the sheet's scroll lock calls.
if (typeof CSS === "undefined" || !CSS.supports) {
  Object.defineProperty(globalThis, "CSS", { value: { ...(globalThis as { CSS?: object }).CSS, supports: () => false, escape: (s: string) => s }, configurable: true })
}

// ...nor Element.getAnimations, which the checkbox and the sheet wait on while they animate.
if (typeof Element !== "undefined" && !Element.prototype.getAnimations) {
  Element.prototype.getAnimations = () => []
}

// jsdom treats a closed [popover] as display:none, and it never opens one, so the sheet would read as hidden.
if (typeof document !== "undefined") {
  const style = document.createElement("style")
  style.textContent = "[popover]{display:block !important}"
  document.head.append(style)
}

export const HOOK_STATE = MOCK_BOARD.tasks.find((t) => t.id === "LUNA-45") as Task

/** A query client with the board and every task seeded, so nothing waits on the mock service. */
export function seededClient() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Number.POSITIVE_INFINITY } } })
  client.setQueryData(boardKeys.board, MOCK_BOARD)
  for (const t of MOCK_BOARD.tasks) client.setQueryData(boardKeys.task(t.id), t)
  return client
}

export function withClient(client: QueryClient = seededClient()) {
  return function Wrapper({ children }: { children: ReactNode }) {
    return <QueryClientProvider client={client}>{children}</QueryClientProvider>
  }
}
