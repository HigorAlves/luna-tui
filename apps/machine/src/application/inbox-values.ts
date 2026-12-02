// What `settings/inbox` holds (RFC 0015, frozen by B4), in the shape the settings areas take their values in. A stored value that does not fit is the default.
import { InboxSettings } from "@hardness/contracts";

const part = InboxSettings.partial().strict();

const stored = (values: Record<string, unknown>): InboxSettings => InboxSettings.safeParse(values).data ?? InboxSettings.parse({});

export const inboxValues = {
  read: (values: Record<string, unknown>): Record<string, unknown> => stored(values),
  patch(current: Record<string, unknown>, given: unknown): Record<string, unknown> {
    const named = new Set(Object.keys((given ?? {}) as object));
    const change = Object.fromEntries(Object.entries(part.parse(given)).filter(([field]) => named.has(field)));
    return InboxSettings.parse({ ...stored(current), ...change });
  },
};
