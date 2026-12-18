// What the thread replies may do by themselves now: a comment on an issue under `settings/tickets`. A person's tap asks nothing.
import type { Machine } from "./machine.ts";

export const repliesAllowed = (m: Pick<Machine, "settings">) => (): boolean => m.settings.enabled("tickets");
